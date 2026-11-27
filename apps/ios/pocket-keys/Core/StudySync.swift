import Foundation
import CryptoKit

struct StudyStateMessage: Codable {
    let id: UUID
    let type: String
    let payload: State
    struct State: Codable {
        let syncID: UUID
        let revision: Int
        let stage: String
        let taskID: String?
        let acknowledged: Bool
        let cancelled: Bool
        let confirmed: Bool
        let results: ExperimentPCResults?
        var independent: IndependentStudyInfo? = nil
        enum CodingKeys: String, CodingKey {
            case syncID = "sync_id", revision, stage, taskID = "task_id", acknowledged, confirmed, cancelled, results, independent
        }
    }
    var isValid: Bool {
        type == "studyState" && (1...1_000_000).contains(payload.revision) &&
        ["practice_ready", "practice_running", "ready", "running", "annotating", "done"].contains(payload.stage)
    }
}

struct StudyInputContext: Equatable {
    let syncID: UUID
    let revision: Int
    let taskID: String
}

extension ExperimentTaskCatalog {
    func studySignature(taskIDs: [String]) -> String? {
        guard isJapaneseStudy, let practiceTasks, practiceTasks.count == (configurationVersion == "ja-short-v2" ? 1 : 2) else { return nil }
        var parts = [configurationVersion]
        for (index, task) in practiceTasks.enumerated() {
            parts += ["practice_\(index + 1)", task.prompt, String(task.prompt.unicodeScalars.count)]
        }
        for id in taskIDs {
            guard let task = task(id: id) else { return nil }
            parts += [id, task.prompt, String(task.expectedCharacterCount)]
        }
        return SHA256.hash(data: Data(parts.joined(separator: "\u{1f}").utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Retained by KeyboardModel so polling continues while the experiment sheet is dismissed for typing.
@MainActor final class StudySynchronizer {
    private weak var model: KeyboardModel?
    private let store: ExperimentStore
    private var timer: Task<Void, Never>?
    private var pending: UUID?
    private var lastResponse: TimeInterval?
    private var previousTask: String?
    private var receipt: (participant: String, session: ExperimentSessionRecord)?
    private var outstandingSyncID: UUID?
    private let independent: IndependentStudyCoordinator

    init(model: KeyboardModel, store: ExperimentStore) {
        self.model = model; self.store = store
        self.independent = IndependentStudyCoordinator(model: model, store: store)
        model.session.onStudyState = { [weak self] message in self?.receive(message) }
        timer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.tick()
                do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
            }
        }
    }
    deinit { timer?.cancel() }

    func tick() {
        if independent.tick() { return }
        guard let model else { return }
        let activeRecords = store.records.filter { record in
            !record.isIndependent && record.assignment.designVersion == "ja_4genre_v1" &&
            record.sessions.contains { $0.startedAt != nil && $0.endedAt == nil }
        }
        guard activeRecords.count <= 1 else {
            model.experimentInputBlocked = true
            model.session.studyInputContext = nil
            model.studySyncStatus = "複数の評価セッションが進行中です。不要なセッションを中止してください。"
            return
        }
        let active = activeRecords.first
        if receipt == nil {
            for record in store.records where !record.isIndependent && record.assignment.designVersion == "ja_4genre_v1" {
                if let session = record.sessions.first(where: { $0.synchronizationID != nil && $0.endedAt != nil && $0.synchronizationConfirmed != true }) {
                    receipt = (record.participantID.value, session)
                    break
                }
            }
        }
        guard receipt != nil || active != nil else {
            if outstandingSyncID != nil {
                model.experimentInputBlocked = false
                model.experimentTextMode = false
                model.session.studyInputContext = nil
                model.studySyncStatus = ""
                model.studyPrompt = ""
                outstandingSyncID = nil
            }
            return
        }
        model.experimentTextMode = true
        if receipt != nil {
            model.experimentInputBlocked = true
            model.session.studyInputContext = nil
        }
        // Link loss immediately closes input; the PC has an independent 4-second lease.
        if model.session.connectionState != .connected || lastResponse.map({ ProcessInfo.processInfo.systemUptime - $0 > 3 }) ?? true {
            model.experimentInputBlocked = true
            model.session.studyInputContext = nil
            model.studySyncStatus = "PCとの同期確認を待っています。入力は停止中です。"
        }
        guard model.session.connectionState == .connected, model.session.supportsStudySync,
              pending == nil, !model.isTextSending, !model.session.isSending else { return }
        let participant: String
        var session: ExperimentSessionRecord
        let action: String
        if let receipt {
            participant = receipt.participant; session = receipt.session; action = session.pcResults == nil ? "cancel" : "received"
        } else if let active, let current = active.sessions.first(where: { $0.startedAt != nil && $0.endedAt == nil }) {
            participant = active.participantID.value; session = current; action = "poll"
        } else { return }
        do {
            if session.synchronizationID == nil {
                try store.ensureSynchronizationID(participantID: participant)
                guard let current = store.record(for: participant)?.sessions.first(where: { $0.sessionID == session.sessionID }) else { return }
                session = current
            }
            guard let syncID = session.synchronizationID,
                  let record = store.record(for: participant),
                  let ids = record.assignment.trialTaskIDs?[session.period - 1],
                  let signature = ExperimentTaskCatalog.bundled()?.studySignature(taskIDs: ids) else { return }
            outstandingSyncID = syncID
            let message = OutgoingMessage(id: UUID(), type: .studySync, payload: MessagePayload(
                action: action, syncID: syncID, revision: session.synchronizationRevision ?? 0,
                participantID: participant, sessionID: session.sessionID, method: session.method.rawValue,
                taskID: session.taskID, configurationVersion: record.configurationVersion,
                attemptNumber: session.effectiveAttemptNumber > 1 ? session.effectiveAttemptNumber : nil, catalogSignature: signature))
            pending = message.id
            model.session.enqueue(message) { [weak self] result in
                guard let self else { return }
                self.pending = nil
                if case .failure(let error) = result {
                    self.model?.experimentInputBlocked = true
                    self.model?.session.studyInputContext = nil
                    if case .rejected(let code) = error {
                        self.model?.studySyncStatus = Self.errorText(code)
                    }
                }
            }
        } catch {
            model.experimentInputBlocked = true
            model.studySyncStatus = "同期状態を保存できません。保存先を確認してください。"
        }
    }

    func receive(_ message: StudyStateMessage) {
        if message.payload.independent != nil { independent.receive(message); return }
        guard let model, message.isValid, message.id == pending,
              message.payload.syncID == outstandingSyncID else { return }
        let state = message.payload
        guard let record = store.records.first(where: { $0.sessions.contains { $0.synchronizationID == state.syncID } }),
              let index = record.sessions.firstIndex(where: { $0.synchronizationID == state.syncID }) else { return }
        let session = record.sessions[index]
        if state.cancelled {
            guard session.endedAt != nil && session.pcResults == nil else { return }
            do { try store.confirmSynchronization(participantID: record.participantID.value, syncID: state.syncID) }
            catch { return }
            receipt = nil; outstandingSyncID = nil
            model.experimentTextMode = false; model.experimentInputBlocked = false
            model.session.studyInputContext = nil
            model.studyPrompt = ""
            model.studySyncStatus = "同期評価を中止しました。未取得の結果は欠測です。"
            return
        }
        guard session.endedAt == nil || session.pcResults != nil else { return }
        guard state.revision >= (session.synchronizationRevision ?? 0) else { return }
        if state.confirmed && state.stage == "done" && state.results == nil && session.pcResults != nil {
            do { try store.confirmSynchronization(participantID: record.participantID.value, syncID: state.syncID) }
            catch { return }
            receipt = nil; outstandingSyncID = nil
            model.experimentTextMode = false; model.experimentInputBlocked = false
            model.session.studyInputContext = nil
            model.studyPrompt = ""
            model.studySyncStatus = "保存済み結果の受領確認を完了しました。質問票へ進んでください。"
            return
        }
        let catalog = ExperimentTaskCatalog.bundled()
        let task: ExperimentTask?
        if state.stage.hasPrefix("practice") {
            guard let id = state.taskID, ["practice_1", "practice_2"].contains(id) else { return }
            task = catalog?.practiceTasks?[id == "practice_1" ? 0 : 1]
        } else if state.stage == "done" {
            guard state.taskID == nil, let results = state.results, results.matches(record: record, index: index) else { return }
            task = nil
        } else {
            guard let id = state.taskID, record.assignment.trialTaskIDs?[index].contains(id) == true else { return }
            task = catalog?.task(id: id)
        }
        do {
            if session.interrupted { try store.resumeInterruptedSession(participantID: record.participantID.value) }
            try store.noteSynchronization(participantID: record.participantID.value, syncID: state.syncID, revision: state.revision)
            lastResponse = ProcessInfo.processInfo.systemUptime
            let key = state.syncID.uuidString + ":" + (state.taskID ?? "done")
            model.experimentTextMode = true
            if previousTask != key {
                model.prepareForExperiment()
                previousTask = key
            }
            model.studyPrompt = StudyPresentation.phonePrompt(method: session.method, synchronizedPrompt: task?.prompt ?? "")
            let labels = ["practice_ready": "練習開始待ち", "practice_running": "練習中（採点なし）",
                          "ready": "PCで開始を押してください", "running": "計測中", "annotating": "計時停止・修正回数を記録中", "done": "結果を保存中"]
            model.studySyncStatus = "\(record.participantID.value) / Session \(session.period) / 第\(session.effectiveAttemptNumber)回 / \(state.taskID ?? "結果") — \(labels[state.stage] ?? state.stage)" + (state.acknowledged ? "" : "（同期確認中）")
            let canInput = state.acknowledged && session.method == .assistiveInput && ["practice_running", "running"].contains(state.stage)
            model.experimentTextMode = true // Both methods stay isolated from ordinary drafts/history.
            model.experimentInputBlocked = !canInput
            model.session.studyInputContext = canInput ? StudyInputContext(syncID: state.syncID, revision: state.revision, taskID: state.taskID!) : nil
            if state.stage == "done", let results = state.results {
                try store.acceptSynchronizedResults(participantID: record.participantID.value, syncID: state.syncID, results: results)
                let updated = store.record(for: record.participantID.value)!.sessions[index]
                receipt = (record.participantID.value, updated)
                if state.confirmed {
                    try store.confirmSynchronization(participantID: record.participantID.value, syncID: state.syncID)
                    receipt = nil
                    model.experimentTextMode = false
                    model.experimentInputBlocked = false
                    model.session.studyInputContext = nil
                    model.studySyncStatus = "結果をiPhoneに保存しました。実験画面で質問票に回答してください。"
                    model.studyPrompt = ""
                    outstandingSyncID = nil
                }
            }
        } catch {
            model.experimentInputBlocked = true
            model.session.studyInputContext = nil
            model.studySyncStatus = "PC結果と保存状態を照合できません。同期は停止しています。"
        }
    }

    static func errorText(_ code: String) -> String {
        switch code {
        case "STUDY_ORDER_REQUIRED": return "割り当てられた先の方式の測定を終了してください。質問票・転送待ちは不要です。"
        case "STUDY_SETUP_REQUIRED": return "初回照合を完了してください。iPhoneを接続したままお待ちください。"
        case "STUDY_ALREADY_COMPLETED": return "この方式は実施済みです。再試験せず保存済み結果を確認してください。"
        case "STUDY_RECONCILIATION_CONFLICT": return "PCとiPhoneの保存記録が一致しません。元の記録を保持して照合を停止しました。"
        case "STUDY_STATE_LOST": return "PCの測定状態が失われています。同じ測定は再開できません。実験担当者が中止として記録してください。"
        case "STUDY_BUSY": return "PCに別の評価画面があります。その評価を確認して閉じてください。"
        case "STUDY_CATALOG_MISMATCH", "STUDY_CONFIGURATION_INVALID": return "iOSとPCの課題内容が一致しません。両方を同じ版へ更新してください。"
        case "STUDY_REAL_INPUT_REQUIRED": return "PCを停止し、通常モードに変更して再開してください。"
        default: return "PCとの評価同期が停止しています（\(code)）。接続とPC画面を確認してください。"
        }
    }
}
