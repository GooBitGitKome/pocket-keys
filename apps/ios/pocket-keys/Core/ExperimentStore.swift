import Combine
import Foundation

@MainActor final class ExperimentStore: ObservableObject {
    @Published private(set) var records: [ExperimentRecord] = []
    @Published private(set) var storageError: String?
    @Published private(set) var selectedParticipantID: String?
    var independentStudyEnabled = false

    private let directory: URL
    private let fileManager: FileManager
    private let writer = DispatchQueue(label: "VirtualKeyboard.ExperimentStore.Writer", qos: .utility)
    private var reservedParticipantIDs = Set<String>()

    init(directory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.directory = directory ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("VirtualKeyboard", isDirectory: true)
            .appendingPathComponent("Experiments", isDirectory: true)
        load()
    }

    var nextParticipantID: String? {
        let used = Set(reservedParticipantIDs.compactMap { Int($0.dropFirst()) })
            .union(records.map { $0.participantID.number })
        guard let next = (1...999).first(where: { !used.contains($0) }) else { return nil }
        return String(format: "P%03d", next)
    }

    var selectedRecord: ExperimentRecord? {
        guard let selectedParticipantID else { return nil }
        return record(for: selectedParticipantID)
    }

    func record(for participantID: String) -> ExperimentRecord? {
        records.first { $0.participantID.value == participantID }
    }

    @discardableResult func create(participantID rawValue: String,
                                   catalog: ExperimentTaskCatalog,
                                   now: Date = Date()) throws -> ExperimentRecord {
        guard catalog.isValid else { throw ExperimentError.invalidTaskCatalog }
        let participant = try ParticipantID(rawValue)
        guard !reservedParticipantIDs.contains(participant.value),
              !records.contains(where: { $0.participantID == participant }) else {
            throw ExperimentError.duplicateParticipantID
        }
        let assignment = try ExperimentAssignment(participant: participant, catalog: catalog)
        var record = ExperimentRecord(participantID: participant, assignment: assignment,
                                      configurationVersion: catalog.configurationVersion, now: now)
        appendEvent(to: &record, type: "experiment_created", target: "participant", now: now)
        try persist(record)
        records.append(record)
        reservedParticipantIDs.insert(participant.value)
        selectedParticipantID = participant.value
        return record
    }

    func select(_ participantID: String?) {
        selectedParticipantID = participantID
    }

    func startIndependentSession(participantID: String, sessionID: String) throws {
        guard !records.contains(where: { $0.sessions.contains { $0.method == .assistiveInput &&
            $0.startedAt != nil && $0.endedAt == nil } }) else { throw ExperimentError.invalidTransition }
        try update(participantID) { record in
            guard record.isIndependent, let index = record.sessions.firstIndex(where: { $0.sessionID == sessionID }),
                  record.sessions[index].method == .assistiveInput, record.sessions[index].startedAt == nil,
                  record.sessions[index].endedAt == nil else { throw ExperimentError.invalidTransition }
            record.sessions[index].startedAt = Date()
            record.sessions[index].synchronizationID = UUID()
            record.sessions[index].synchronizationRevision = 0
            record.sessions[index].interrupted = false
            refreshIndependentState(&record)
            appendEvent(to: &record, type: "session_requested", target: sessionID)
        }
    }

    func noteIndependentState(participantID: String, sessionID: String, measurementID: UUID, revision: Int) throws {
        guard let current = record(for: participantID)?.sessions.first(where: { $0.sessionID == sessionID }) else {
            throw ExperimentError.recordNotFound
        }
        if current.synchronizationID == measurementID && current.synchronizationRevision == revision && !current.interrupted { return }
        try update(participantID) { record in
            guard record.isIndependent, let index = record.sessions.firstIndex(where: { $0.sessionID == sessionID }),
                  (1...1_000_000).contains(revision), record.sessions[index].endedAt == nil,
                  record.sessions[index].synchronizationID == nil || record.sessions[index].synchronizationID == measurementID ||
                    (record.sessions[index].synchronizationRevision ?? 0) == 0,
                  revision >= (record.sessions[index].synchronizationRevision ?? 0) else { throw ExperimentError.invalidPCResults }
            record.sessions[index].synchronizationID = measurementID
            record.sessions[index].synchronizationRevision = revision
            record.sessions[index].startedAt = record.sessions[index].startedAt ?? Date()
            record.sessions[index].interrupted = false
            refreshIndependentState(&record)
        }
    }

    func acceptIndependentResults(participantID: String, results: ExperimentPCResults) throws {
        guard let current = record(for: participantID), current.isIndependent,
              let index = current.sessions.firstIndex(where: { $0.sessionID == results.sessionID }),
              results.matches(record: current, index: index) else { throw ExperimentError.invalidPCResults }
        if let existing = current.sessions[index].pcResults {
            guard existing == results else { throw ExperimentError.invalidPCResults }
            return
        }
        guard current.sessions[index].endedAt == nil else { throw ExperimentError.invalidPCResults }
        try update(participantID) { record in
            let formatter = ISO8601DateFormatter()
            record.sessions[index].pcResults = results
            record.sessions[index].synchronizationID = results.measurementID
            record.sessions[index].synchronizationConfirmed = false
            // Wall timestamps describe context only. Duration always comes from PC monotonic intervals.
            record.sessions[index].startedAt = results.startTimestampUTC.flatMap { formatter.date(from: $0) }
            record.sessions[index].endedAt = results.endTimestampUTC.flatMap { formatter.date(from: $0) }
            record.sessions[index].inputStoppedAt = record.sessions[index].endedAt
            record.sessions[index].durationSeconds = results.durationSeconds
            record.sessions[index].outcome = results.outcome
            record.sessions[index].correctionCount = results.correctionCount
            record.sessions[index].correctionMissingReason = results.correctionCount == nil ? "not_observed" : nil
            record.sessions[index].timingInvalid = false
            record.sessions[index].interrupted = false
            refreshIndependentState(&record)
            appendEvent(to: &record, type: "pc_results_imported", target: results.sessionID,
                        metadata: ["clock_basis": "pc_monotonic"])
        }
    }

    func saveIndependentQuestionnaire(participantID: String, sessionID: String, fatigue: Int, usability: Int) throws {
        try update(participantID) { record in
            guard record.isIndependent, (0...10).contains(fatigue), (0...10).contains(usability),
                  let index = record.sessions.firstIndex(where: { $0.sessionID == sessionID }),
                  record.sessions[index].endedAt != nil, record.sessions[index].questionnaire == nil else {
                throw ExperimentError.invalidQuestionnaire
            }
            record.sessions[index].questionnaire = ExperimentQuestionnaire(fatigue: fatigue, usability: usability)
            refreshIndependentState(&record)
            appendEvent(to: &record, type: "questionnaire_saved", target: sessionID)
        }
    }

    private func refreshIndependentState(_ record: inout ExperimentRecord) {
        if record.sessions.allSatisfy({ $0.endedAt != nil && $0.questionnaire != nil }) {
            record.state = record.finalQuestionnaire == nil ? .finalQuestionnaire : .completed
        } else if let index = record.sessions.firstIndex(where: { $0.endedAt == nil }) {
            record.state = record.sessions[index].startedAt == nil ? (index == 0 ? .session1Ready : .session2Ready) :
                (index == 0 ? .session1Running : .session2Running)
        } else {
            record.state = record.sessions[0].questionnaire == nil ? .session1Questionnaire : .session2Questionnaire
        }
    }

    func startSession(participantID: String, now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) throws {
        guard record(for: participantID)?.isIndependent != true else { throw ExperimentError.invalidTransition }
        if record(for: participantID)?.assignment.designVersion == "ja_4genre_v1" {
            guard !records.contains(where: { record in
                record.assignment.designVersion == "ja_4genre_v1" && record.sessions.contains(where: {
                    ($0.startedAt != nil && $0.endedAt == nil) ||
                    ($0.synchronizationID != nil && $0.endedAt != nil && $0.synchronizationConfirmed != true)
                })
            }) else { throw ExperimentError.invalidTransition }
        }
        try update(participantID) { record in
            let index = record.state == .session1Ready ? 0 : (record.state == .session2Ready ? 1 : record.sessions.count)
            guard index < 2 else { throw ExperimentError.invalidTransition }
            let expectedState: ExperimentRecordState = index == 0 ? .session1Ready : .session2Ready
            guard record.state == expectedState else { throw ExperimentError.invalidTransition }
            record.sessions[index].startedAt = now
            record.sessions[index].startedUptime = uptime
            record.sessions[index].bootSessionEstimate = now.timeIntervalSince1970 - uptime
            record.sessions[index].interrupted = false
            record.state = index == 0 ? .session1Running : .session2Running
            appendEvent(to: &record, type: "session_started", target: record.sessions[index].sessionID,
                        now: now, uptime: uptime)
        }
    }

    func prepareRepeat(participantID: String, sessionID: String, reason: ExperimentRepeatReason) throws {
        // Repeat history remains readable/exportable; no new attempt may be prepared.
        throw ExperimentError.invalidTransition
    }

    func closePreparedLegacyRepeat(participantID: String) throws {
        try update(participantID) { record in
            guard !record.isIndependent, record.repeatReturnState != nil,
                  record.primarySessions.allSatisfy({ $0.endedAt != nil && $0.questionnaire != nil }),
                  record.sessions.contains(where: { !$0.isPrimaryAttempt && $0.startedAt == nil && $0.endedAt == nil }),
                  !record.sessions.contains(where: { $0.startedAt != nil && $0.endedAt == nil }) else {
                throw ExperimentError.invalidTransition
            }
            // Retain even the empty prepared slot/history; do not fabricate a new measurement.
            record.repeatReturnState = nil
            record.state = record.finalQuestionnaire == nil ? .finalQuestionnaire : .completed
            record.exportStatus = "export_pending"
            appendEvent(to: &record, type: "prepared_repeat_cancelled", target: "experiment")
        }
    }

    func stopTaskTimer(participantID: String, now: Date = Date(),
                       uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) throws {
        try update(participantID) { record in
            guard let index = record.sessions.firstIndex(where: { $0.startedAt != nil && $0.endedAt == nil }),
                  record.state == (index == 0 ? .session1Running : .session2Running),
                  !record.sessions[index].interrupted else { throw ExperimentError.invalidTransition }
            guard record.sessions[index].inputStoppedAt == nil else { return }
            let session = record.sessions[index]
            record.sessions[index].inputStoppedAt = now
            record.sessions[index].durationSeconds = session.timingInvalid ? nil :
                session.startedUptime.flatMap { uptime >= $0 ? uptime - $0 : nil }
            appendEvent(to: &record, type: "input_stopped", target: session.sessionID, now: now, uptime: uptime)
        }
    }

    func completeTask(participantID: String, outcome: ExperimentTaskOutcome,
                      correctionCount: Int?, missingReason: String? = nil,
                      now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) throws {
        try update(participantID) { record in
            guard !record.isIndependent else { throw ExperimentError.invalidTransition }
            guard let index = record.sessions.firstIndex(where: { $0.startedAt != nil && $0.endedAt == nil }) else {
                // A repeated Complete after persistence is harmless.
                if record.sessions.contains(where: { $0.outcome == outcome && $0.endedAt != nil }) { return }
                throw ExperimentError.invalidTransition
            }
            let expectedState: ExperimentRecordState = index == 0 ? .session1Running : .session2Running
            guard record.state == expectedState,
                  correctionCount.map({ $0 >= 0 }) ?? (missingReason?.isEmpty == false) else {
                throw ExperimentError.invalidTransition
            }
            guard record.assignment.designVersion != "ja_4genre_v1" || outcome == .aborted else {
                throw ExperimentError.invalidPCResults
            }
            let startUptime = record.sessions[index].startedUptime
            let duration = record.sessions[index].inputStoppedAt != nil ? record.sessions[index].durationSeconds :
                (record.sessions[index].timingInvalid ? nil : startUptime.flatMap { uptime >= $0 ? uptime - $0 : nil })
            record.sessions[index].endedAt = record.sessions[index].inputStoppedAt ?? now
            record.sessions[index].durationSeconds = record.assignment.designVersion == "ja_4genre_v1" ? nil : duration
            record.sessions[index].outcome = outcome
            record.sessions[index].correctionCount = correctionCount
            record.sessions[index].correctionMissingReason = correctionCount == nil ? missingReason : nil
            record.state = index == 0 ? .session1Questionnaire : .session2Questionnaire
            appendEvent(to: &record, type: "task_\(outcome.rawValue)", target: record.sessions[index].taskID,
                        metadata: ["correction_count": correctionCount.map { String($0) } ?? ""],
                        now: now, uptime: uptime)
        }
    }

    func importPCResults(participantID: String, data: Data, now: Date = Date()) throws {
        guard data.count <= 65536,
              let results = try? JSONDecoder().decode(ExperimentPCResults.self, from: data) else {
            throw ExperimentError.invalidPCResults
        }
        if record(for: participantID)?.isIndependent == true {
            try acceptIndependentResults(participantID: participantID, results: results)
            return
        }
        try update(participantID) { record in
            guard let index = record.sessions.firstIndex(where: { $0.startedAt != nil && $0.endedAt == nil }),
                  record.state == (index == 0 ? .session1Running : .session2Running),
                  results.matches(record: record, index: index),
                  record.sessions[index].pcResults == nil else { throw ExperimentError.invalidPCResults }
            record.sessions[index].pcResults = results
            record.sessions[index].inputStoppedAt = now
            record.sessions[index].endedAt = now
            record.sessions[index].durationSeconds = results.durationSeconds
            record.sessions[index].timingInvalid = false
            record.sessions[index].interrupted = false
            record.sessions[index].outcome = results.outcome
            record.sessions[index].correctionCount = results.correctionCount
            record.sessions[index].correctionMissingReason = results.correctionCount == nil ? "not_observed" : nil
            record.state = index == 0 ? .session1Questionnaire : .session2Questionnaire
            appendEvent(to: &record, type: "pc_results_imported", target: record.sessions[index].sessionID,
                        metadata: ["clock_basis": "pc_monotonic"], now: now)
        }
    }

    func ensureSynchronizationID(participantID: String) throws {
        guard let record = record(for: participantID),
              let session = record.sessions.first(where: { $0.startedAt != nil && $0.endedAt == nil }),
              session.synchronizationID == nil else { return }
        try update(participantID) { record in
            guard let index = record.sessions.firstIndex(where: { $0.startedAt != nil && $0.endedAt == nil }) else { throw ExperimentError.invalidTransition }
            record.sessions[index].synchronizationID = UUID()
            record.sessions[index].synchronizationRevision = 0
        }
    }

    func noteSynchronization(participantID: String, syncID: UUID, revision: Int) throws {
        guard let record = record(for: participantID),
              let session = record.sessions.first(where: { $0.synchronizationID == syncID }),
              (1...1_000_000).contains(revision), revision >= (session.synchronizationRevision ?? 0) else { throw ExperimentError.invalidPCResults }
        if revision == session.synchronizationRevision { return }
        try update(participantID) { record in
            let index = record.sessions.firstIndex(where: { $0.synchronizationID == syncID })!
            record.sessions[index].synchronizationRevision = revision
        }
    }

    func acceptSynchronizedResults(participantID: String, syncID: UUID, results: ExperimentPCResults) throws {
        guard let record = record(for: participantID),
              let index = record.sessions.firstIndex(where: { $0.synchronizationID == syncID }),
              results.matches(record: record, index: index) else { throw ExperimentError.invalidPCResults }
        if let existing = record.sessions[index].pcResults {
            guard existing == results else { throw ExperimentError.invalidPCResults }
            return
        }
        try importPCResults(participantID: participantID, data: JSONEncoder().encode(results))
    }

    func confirmSynchronization(participantID: String, syncID: UUID) throws {
        try update(participantID) { record in
            guard let index = record.sessions.firstIndex(where: { $0.synchronizationID == syncID }),
                  record.sessions[index].endedAt != nil else { throw ExperimentError.invalidTransition }
            record.sessions[index].synchronizationConfirmed = true
        }
    }

    func resumeInterruptedSession(participantID: String,
                                  uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) throws {
        try update(participantID) { record in
            guard let index = record.sessions.firstIndex(where: { $0.interrupted && $0.endedAt == nil }),
                  record.state == (index == 0 ? .session1Running : .session2Running) else {
                throw ExperimentError.invalidTransition
            }
            if record.sessions[index].inputStoppedAt == nil, let started = record.sessions[index].startedUptime, uptime < started {
                record.sessions[index].startedUptime = nil
                record.sessions[index].timingInvalid = true
            }
            record.sessions[index].interrupted = false
            appendEvent(to: &record, type: "session_resumed", target: record.sessions[index].sessionID,
                        uptime: uptime)
        }
    }

    func saveSessionQuestionnaire(participantID: String, fatigue: Int, usability: Int) throws {
        try update(participantID) { record in
            guard (0...10).contains(fatigue), (0...10).contains(usability),
                  let index = record.sessions.firstIndex(where: { $0.endedAt != nil && $0.questionnaire == nil }) else {
                throw ExperimentError.invalidQuestionnaire
            }
            let expected: ExperimentRecordState = index == 0 ? .session1Questionnaire : .session2Questionnaire
            guard record.state == expected else { throw ExperimentError.invalidTransition }
            record.sessions[index].questionnaire = ExperimentQuestionnaire(fatigue: fatigue, usability: usability)
            record.state = record.repeatReturnState ?? (index == 0 ? .session2Ready : .finalQuestionnaire)
            record.repeatReturnState = nil
            appendEvent(to: &record, type: "questionnaire_saved", target: record.sessions[index].sessionID)
        }
    }

    func saveFinalQuestionnaire(participantID: String, preference: String, comments: String?) throws {
        try update(participantID) { record in
            guard record.state == .finalQuestionnaire,
                  ["conventional", "assistive_input", "no_preference"].contains(preference),
                  record.finalQuestionnaire == nil,
                  comments.map({ $0.count <= 5000 }) ?? true else { throw ExperimentError.invalidQuestionnaire }
            record.finalQuestionnaire = ExperimentQuestionnaire(preferredMethod: preference, comments: comments)
            record.state = .completed
            record.exportStatus = "export_pending"
            appendEvent(to: &record, type: "experiment_completed", target: "experiment")
        }
    }

    func setExported(participantID: String) throws {
        try update(participantID) { record in
            guard record.state == .completed || record.state == .exportPending || record.state == .exported else {
                throw ExperimentError.invalidTransition
            }
            record.state = .exported
            record.exportStatus = "exported"
            appendEvent(to: &record, type: "export_shared", target: "experiment")
        }
    }

    func recordMailStatus(participantID: String, status: String) throws {
        try update(participantID) { record in
            guard record.finalQuestionnaire != nil,
                  ["mail_queued", "mail_draft", "mail_cancelled", "mail_failed"].contains(status) else {
                throw ExperimentError.invalidTransition
            }
            record.exportStatus = status
            if status == "mail_queued" { record.state = .exported }
            appendEvent(to: &record, type: status, target: "experiment")
        }
    }

    func recordEvent(participantID: String, type: String, target: String,
                     correlationID: UUID? = nil, metadata: [String: String] = [:],
                     now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let index = records.firstIndex(where: { $0.participantID.value == participantID }) else { return }
        var record = records[index]
        guard let active = record.sessions.first(where: { $0.startedAt != nil && $0.endedAt == nil &&
            (!record.isIndependent || $0.method == .assistiveInput) }),
              active.inputStoppedAt == nil, !active.interrupted else { return }
        appendEvent(to: &record, type: type, target: target, correlationID: correlationID,
                    metadata: metadata, now: now, uptime: uptime)
        record.updatedAt = now
        records[index] = record
        persistAsync(record)
    }

    func flush() {
        writer.sync {}
    }

    private func update(_ participantID: String, mutation: (inout ExperimentRecord) throws -> Void) throws {
        guard let index = records.firstIndex(where: { $0.participantID.value == participantID }) else {
            throw ExperimentError.recordNotFound
        }
        var updated = records[index]
        try mutation(&updated)
        updated.updatedAt = Date()
        try persist(updated)
        records[index] = updated
    }

    private func appendEvent(to record: inout ExperimentRecord, type: String, target: String,
                             correlationID: UUID? = nil, metadata: [String: String] = [:],
                             now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let session = record.sessions.first(where: { $0.sessionID == target || $0.taskID == target }) ??
            record.sessions.first(where: { $0.startedAt != nil && $0.endedAt == nil &&
                (!record.isIndependent || $0.method == .assistiveInput) }) ??
            record.sessions.last(where: { $0.questionnaire == nil && $0.startedAt != nil })
        let elapsed = session?.startedUptime.map { uptime >= $0 ? Int64((uptime - $0) * 1000) : nil } ?? nil
        var eventMetadata = metadata
        if let session { eventMetadata["attempt_number"] = String(session.effectiveAttemptNumber) }
        record.events.append(ExperimentEvent(sequence: record.events.count + 1, eventID: UUID(),
            timestamp: now, elapsedMilliseconds: elapsed, sessionID: session?.sessionID,
            taskID: session?.taskID, method: session?.method, eventType: type,
            eventTarget: target, correlationID: correlationID, metadata: eventMetadata))
    }

    private func load() {
        guard let urls = try? fileManager.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: nil).filter({ $0.pathExtension == "json" }) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let filename = url.deletingPathExtension().lastPathComponent
            if filename.range(of: #"^P[0-9]{3}_experiment$"#, options: .regularExpression) != nil {
                reservedParticipantIDs.insert(String(filename.prefix(4)))
            }
            guard let data = try? Data(contentsOf: url),
                  let record = try? decoder.decode(ExperimentRecord.self, from: data) else {
                storageError = "保存済みの実験ファイルを読み込めません。元ファイルは保持されています。"
                continue
            }
            guard record.isValid else {
                storageError = "未対応の実験データ形式があります。元ファイルは保持されています。"
                continue
            }
            guard !records.contains(where: { $0.participantID == record.participantID }) else { continue }
            var recovered = record
            if let index = recovered.sessions.firstIndex(where: { $0.startedAt != nil && $0.endedAt == nil }) {
                recovered.sessions[index].interrupted = true
                let currentUptime = ProcessInfo.processInfo.systemUptime
                let currentBootEstimate = Date().timeIntervalSince1970 - currentUptime
                let rebooted = recovered.sessions[index].bootSessionEstimate.map {
                    abs(currentBootEstimate - $0) > 300
                } ?? (recovered.sessions[index].startedUptime.map { currentUptime < $0 } ?? false)
                if rebooted {
                    recovered.sessions[index].startedUptime = nil
                    if recovered.sessions[index].inputStoppedAt == nil {
                        recovered.sessions[index].timingInvalid = true
                    }
                }
                appendEvent(to: &recovered, type: "session_interrupted",
                            target: recovered.sessions[index].sessionID)
                recovered.updatedAt = Date()
                try? persist(recovered)
            }
            records.append(recovered)
        }
        selectedParticipantID = records.last(where: { $0.state != .exported })?.participantID.value
    }

    private func persist(_ record: ExperimentRecord) throws {
        do {
            let data = try encoder().encode(record)
            let url = recordURL(record.participantID.value)
            let directory = self.directory
            let manager = fileManager
            try writer.sync {
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                #if os(iOS)
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                #else
                try data.write(to: url, options: .atomic)
                #endif
            }
        } catch {
            storageError = "実験データを保存できませんでした"
            throw ExperimentError.storageUnavailable
        }
    }

    private func persistAsync(_ record: ExperimentRecord) {
        let url = recordURL(record.participantID.value)
        let directory = self.directory
        writer.async {
            do {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.sortedKeys]
                let data = try encoder.encode(record)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                #if os(iOS)
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                #else
                try data.write(to: url, options: .atomic)
                #endif
            } catch {
                Task { @MainActor [weak self] in
                    self?.storageError = "実験イベントを保存できませんでした。測定記録を確認してください。"
                }
            }
        }
    }

    private func recordURL(_ participantID: String) -> URL {
        directory.appendingPathComponent("\(participantID)_experiment.json")
    }

    private func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}
