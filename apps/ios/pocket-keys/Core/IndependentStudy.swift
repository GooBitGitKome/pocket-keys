import Foundation

struct IndependentCompletion: Codable, Equatable {
    let sessionID: String
    let method: ExperimentMethod
    let configurationVersion: String
    var measurementID: UUID?
    var results: ExperimentPCResults?
    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id", method, configurationVersion = "configuration_version"
        case measurementID = "measurement_id", results
    }
}

struct IndependentStudyInfo: Codable {
    let participantID: String
    let sessionID: String
    let configurationVersion: String
    let status: String
    enum CodingKeys: String, CodingKey {
        case participantID = "participant_id", sessionID = "session_id"
        case configurationVersion = "configuration_version", status
    }
}

/// Selected-participant result queries do not start a test. Only an explicit iOS
/// start request creates an assistive block; conventional blocks originate on PC.
@MainActor final class IndependentStudyCoordinator {
    private weak var model: KeyboardModel?
    private let store: ExperimentStore
    private var pending: (message: OutgoingMessage, fingerprint: String?)?
    private var registered: Set<String> = []
    private var initialized = false
    private var queryIndex = 0
    private var lastResponse: TimeInterval?
    private var inputKey: String?
    private var controlledInput = false

    init(model: KeyboardModel, store: ExperimentStore) { self.model = model; self.store = store }

    private func completions(_ record: ExperimentRecord) -> [IndependentCompletion] {
        record.primarySessions.filter { $0.endedAt != nil }.map {
            IndependentCompletion(sessionID: $0.sessionID, method: $0.method,
                configurationVersion: record.configurationVersion,
                measurementID: $0.synchronizationID, results: record.isIndependent ? $0.pcResults : nil)
        }
    }

    private func fingerprint(_ record: ExperimentRecord) -> String {
        record.participantID.value + ":" + record.primarySessions.map {
            $0.sessionID + ":" + ($0.endedAt.map { String($0.timeIntervalSince1970) } ?? "pending")
        }.joined(separator: ":")
    }

    @discardableResult func tick() -> Bool {
        guard let model else { return false }
        guard store.independentStudyEnabled || !store.records.isEmpty else { return false }
        // Existing old-format in-flight work keeps its original protocol until terminal receipt.
        if store.records.contains(where: { !$0.isIndependent && $0.sessions.contains {
            ($0.startedAt != nil && $0.endedAt == nil) ||
            ($0.endedAt != nil && $0.synchronizationID != nil && $0.synchronizationConfirmed != true)
        } }) { return false }
        let active = store.records.first { $0.isIndependent && $0.sessions.contains {
            $0.method == .assistiveInput && $0.startedAt != nil && $0.endedAt == nil
        } }
        if active != nil && !controlledInput {
            model.experimentTextMode = true
            model.experimentInputBlocked = true
            model.session.studyInputContext = nil
        } else if active == nil && controlledInput { releaseInput() }
        let selected = active ?? store.selectedRecord.flatMap { $0.isIndependent ? $0 : nil }
        guard store.storageError == nil else {
            blockInput()
            model.studySyncStatus = "保存済み記録を読み込めません。元ファイルを保持し、PC台帳の初期化を停止しています。"
            return true
        }
        if controlledInput && (model.session.connectionState != .connected ||
            lastResponse.map({ ProcessInfo.processInfo.systemUptime - $0 > 3 }) ?? true) {
            blockInput()
        }
        guard model.session.connectionState == .connected else {
            registered = []; initialized = false; pending = nil
            if selected != nil { model.studySyncStatus = "PCへ接続すると、保存済み結果を照合・統合できます。" }
            return selected != nil
        }
        guard model.session.supportsIndependentStudy else {
            if selected != nil { model.studySyncStatus = "独立試験に対応したPC版へ更新してください。" }
            return selected != nil
        }
        guard pending == nil, !model.isTextSending, !model.session.isSending else { return true }
        if let record = store.records.first(where: { !registered.contains(fingerprint($0)) }) {
            send(record: record, session: record.sessions[0], action: "register",
                 completions: completions(record), fingerprint: fingerprint(record))
            return true
        }
        if !initialized {
            // P001 supplies a valid catalog context even on a fresh install with no participants.
            let record: ExperimentRecord
            if let first = store.records.first { record = first }
            else {
                guard let catalog = ExperimentTaskCatalog.bundled(configurationVersion: "ja-short-v2"),
                      let participant = try? ParticipantID("P001"),
                      let assignment = try? ExperimentAssignment(participant: participant, catalog: catalog) else { return true }
                record = ExperimentRecord(participantID: participant, assignment: assignment,
                    configurationVersion: "ja-short-v2", now: Date())
            }
            send(record: record, session: record.sessions[0], action: "initialize")
            return true
        }
        guard let selected else { return false }
        let sessions = selected.sessions.filter { $0.endedAt == nil || $0.synchronizationConfirmed != true }
        guard !sessions.isEmpty else { releaseInput(); return true }
        let session = sessions[queryIndex % sessions.count]
        queryIndex += 1
        let action: String
        if session.pcResults != nil { action = "received" }
        else if session.method == .assistiveInput && session.startedAt != nil &&
                    (session.synchronizationRevision ?? 0) == 0 { action = "start" }
        else { action = "status" }
        send(record: selected, session: session, action: action)
        return true
    }

    private func send(record: ExperimentRecord, session: ExperimentSessionRecord, action: String,
                      completions: [IndependentCompletion]? = nil, fingerprint: String? = nil) {
        guard let model, let catalog = ExperimentTaskCatalog.bundled(configurationVersion: "ja-short-v2"),
              let participant = try? ParticipantID(record.participantID.value),
              let assignment = try? ExperimentAssignment(participant: participant, catalog: catalog),
              let ids = assignment.trialTaskIDs?[session.period - 1],
              let signature = catalog.studySignature(taskIDs: ids) else { return }
        let message = OutgoingMessage(id: UUID(), type: .studySync, payload: MessagePayload(
            action: action, syncID: session.synchronizationID ?? UUID(), revision: session.synchronizationRevision ?? 0,
            participantID: record.participantID.value, sessionID: session.sessionID,
            method: assignment.methods[session.period - 1].rawValue, taskID: assignment.taskIDs[session.period - 1],
            configurationVersion: "ja-short-v2", catalogSignature: signature, completedSessions: completions))
        pending = (message, fingerprint)
        model.session.enqueue(message) { [weak self] result in
            guard let self else { return }
            self.pending = nil
            if case .failure(let error) = result {
                self.blockInput()
                if case .rejected(let code) = error { self.model?.studySyncStatus = StudySynchronizer.errorText(code) }
            }
        }
    }

    func receive(_ message: StudyStateMessage) {
        guard let model, let pending, message.id == pending.message.id, message.isValid,
              let info = message.payload.independent, info.configurationVersion == "ja-short-v2",
              info.participantID == pending.message.payload.participantID,
              info.sessionID == pending.message.payload.sessionID,
              ["registered", "initialized", "not_started", "legacy_completed", "practice_ready", "practice_running",
               "ready", "running", "annotating", "done"].contains(info.status) else { return }
        if info.status == "registered", pending.message.payload.action == "register" {
            if let fingerprint = pending.fingerprint { registered.insert(fingerprint) }
            model.studySyncStatus = "保存済み記録をPC台帳へ照合しています。"
            return
        }
        if info.status == "initialized", pending.message.payload.action == "initialize" {
            initialized = true
            model.studySyncStatus = "初回照合が完了しました。PC試験はiPhone未接続でも実施できます。"
            return
        }
        guard let record = store.record(for: info.participantID), record.isIndependent,
              let session = record.sessions.first(where: { $0.sessionID == info.sessionID }) else { return }
        if info.status == "not_started" {
            if session.startedAt != nil && (session.synchronizationRevision ?? 0) > 0 {
                blockInput()
                model.studySyncStatus = "PC台帳に測定がありません。保存先と接続先PCを確認してください。再試験は開始しません。"
            }
            return
        }
        if info.status == "legacy_completed" {
            blockInput()
            model.studySyncStatus = "PCに旧条件の終了記録があります。元のiPhone記録で結果を確認してください。"
            return
        }
        let state = message.payload
        do {
            if session.endedAt == nil {
                try store.noteIndependentState(participantID: info.participantID, sessionID: info.sessionID,
                                               measurementID: state.syncID, revision: state.revision)
            }
            if state.stage == "done" {
                guard let results = state.results, results.measurementID == state.syncID else { return }
                try store.acceptIndependentResults(participantID: info.participantID, results: results)
                if state.confirmed {
                    try store.confirmSynchronization(participantID: info.participantID, syncID: state.syncID)
                }
                if session.method == .assistiveInput { releaseInput() }
                model.studySyncStatus = "結果をiPhoneに保存しました。方式ごとの質問票に回答してください。"
                return
            }
            guard session.method == .assistiveInput else { return }
            let catalog = ExperimentTaskCatalog.bundled(configurationVersion: "ja-short-v2")
            let task = state.stage.hasPrefix("practice") ? catalog?.practiceTasks?.first :
                state.taskID.flatMap { catalog?.task(id: $0) }
            guard let task, task.taskID == state.taskID,
                  state.stage.hasPrefix("practice") || record.assignment.trialTaskIDs?[session.period - 1].contains(task.taskID) == true else { return }
            lastResponse = ProcessInfo.processInfo.systemUptime
            controlledInput = true
            let participantID = info.participantID
            let handler: (String, String?, UUID?, [String: String]) -> Void = { [weak store] type, target, correlationID, metadata in
                store?.recordEvent(participantID: participantID, type: type, target: target ?? "event",
                                   correlationID: correlationID, metadata: metadata)
            }
            model.experimentEventHandler = handler
            model.session.experimentEventHandler = handler
            let key = state.syncID.uuidString + ":" + task.taskID
            if inputKey != key { model.prepareForExperiment(); inputKey = key }
            model.studyPrompt = task.prompt
            model.experimentTextMode = true
            let canInput = state.acknowledged && ["practice_running", "running"].contains(state.stage)
            model.experimentInputBlocked = !canInput
            model.session.studyInputContext = canInput ? StudyInputContext(syncID: state.syncID, revision: state.revision, taskID: task.taskID) : nil
            model.studySyncStatus = "Session \(session.period) / \(state.stage.hasPrefix("practice") ? "練習1問" : task.taskID) — \(state.acknowledged ? "PC画面で開始・完了を操作してください" : "同期確認中")"
        } catch {
            blockInput()
            model.studySyncStatus = "結果と保存状態を照合できません。元の記録を保持して進行を停止しました。"
        }
    }

    private func blockInput() {
        guard controlledInput else { return }
        model?.experimentInputBlocked = true
        model?.session.studyInputContext = nil
    }

    private func releaseInput() {
        guard controlledInput || (store.selectedRecord?.isIndependent == true && model?.experimentTextMode == true) else { return }
        controlledInput = false
        model?.experimentInputBlocked = false
        model?.experimentTextMode = false
        model?.session.studyInputContext = nil
        model?.studyPrompt = ""
        model?.experimentEventHandler = nil
        model?.session.experimentEventHandler = nil
        inputKey = nil
    }
}
