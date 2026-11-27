import Foundation

enum ExperimentMethod: String, Codable, CaseIterable, Identifiable {
    case conventional
    case assistiveInput = "assistive_input"
    var id: String { rawValue }
    var displayName: String { self == .conventional ? "Conventional" : "Assistive Input" }
}

struct ParticipantID: Codable, Hashable, Identifiable {
    let value: String
    var id: String { value }
    var number: Int { Int(value.dropFirst()) ?? 0 }
    var isOdd: Bool { number % 2 == 1 }

    init(_ rawValue: String) throws {
        let canonical = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard canonical.range(of: #"^P[0-9]{3}$"#, options: .regularExpression) != nil,
              let number = Int(canonical.dropFirst()), (1...999).contains(number) else {
            throw ExperimentError.invalidParticipantID
        }
        value = canonical
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(container.decode(String.self, forKey: .value))
    }

    private enum CodingKeys: String, CodingKey { case value }
}

enum ExperimentError: Error, Equatable {
    case invalidParticipantID
    case duplicateParticipantID
    case invalidTaskCatalog
    case invalidTransition
    case invalidQuestionnaire
    case storageUnavailable
    case invalidPCResults
    case recordNotFound
}

struct ExperimentAssignment: Codable, Equatable {
    let designVersion: String?
    let methods: [ExperimentMethod]
    let taskIDs: [String]
    let expectedCharacterCounts: [Int]
    var trialTaskIDs: [[String]]? = nil

    init(participant: ParticipantID, catalog: ExperimentTaskCatalog) throws {
        guard catalog.isValid,
              let countA = catalog.task(id: "task_a")?.expectedCharacterCount,
              let countB = catalog.task(id: "task_b")?.expectedCharacterCount else {
            throw ExperimentError.invalidTaskCatalog
        }
        designVersion = catalog.isJapaneseStudy ? "ja_4genre_v1" : "counterbalanced_4_group_v1"
        methods = participant.isOdd ? [.conventional, .assistiveInput] : [.assistiveInput, .conventional]
        let aFirst = ((participant.number - 1) / 2) % 2 == 0
        taskIDs = aFirst ? ["task_a", "task_b"] : ["task_b", "task_a"]
        if catalog.isJapaneseStudy {
            let sets = aFirst ? ["a", "b"] : ["b", "a"]
            let orders = sets.enumerated().map { period, setID in
                Self.orderedTaskIDs(participant: participant, period: period, setID: setID)
            }
            trialTaskIDs = orders
            expectedCharacterCounts = orders.map { ids in
                ids.reduce(0) { $0 + (catalog.task(id: $1)?.expectedCharacterCount ?? 0) }
            }
        } else {
            expectedCharacterCounts = aFirst ? [countA, countB] : [countB, countA]
        }
    }
}

// Rotate genres independently of the four method/set groups, balancing all positions over 16 IDs.
extension ExperimentAssignment {
    static func orderedTaskIDs(participant: ParticipantID, period: Int, setID: String) -> [String] {
        let offset = ((participant.number - 1) / 4 + period * 2) % 4
        return (0..<4).map { "ja_\(setID)\(($0 + offset) % 4 + 1)" }
    }
}

struct ExperimentTask: Codable, Equatable, Identifiable {
    let taskID: String
    let title: String
    let instructions: String
    let prompt: String
    let expectedCharacterCount: Int
    let researcherNotes: String?
    var setID: String? = nil
    var genre: String? = nil
    var id: String { taskID }

    enum CodingKeys: String, CodingKey {
        case taskID = "task_id", title, instructions, prompt
        case expectedCharacterCount = "expected_character_count"
        case researcherNotes = "researcher_notes"
        case setID = "set_id", genre
    }

    var isValid: Bool {
        !taskID.isEmpty && !title.isEmpty && !instructions.isEmpty && !prompt.isEmpty &&
        expectedCharacterCount == prompt.count
    }
}

struct ExperimentTaskCatalog: Codable {
    let configurationVersion: String
    let tasks: [ExperimentTask]
    var practiceTasks: [ExperimentTask]? = nil

    enum CodingKeys: String, CodingKey {
        case configurationVersion = "configuration_version", tasks
        case practiceTasks = "practice_tasks"
    }

    var isJapaneseStudy: Bool { ["ja-short-v1", "ja-short-v2"].contains(configurationVersion) }

    var isValid: Bool {
        let basic = !configurationVersion.isEmpty && tasks.count >= 2 &&
        tasks.allSatisfy(\.isValid) && Set(tasks.map(\.taskID)).count == tasks.count &&
        tasks.contains(where: { $0.taskID == "task_a" }) &&
        tasks.contains(where: { $0.taskID == "task_b" })
        guard basic else { return false }
        guard isJapaneseStudy else { return true }
        let genres = ["daily_schedule", "daily_thanks", "business_request", "business_report"]
        for setID in ["a", "b"] {
            for number in 1...4 {
                guard let task = task(id: "ja_\(setID)\(number)"), task.setID == setID,
                      task.genre == genres[number - 1] else { return false }
            }
        }
        return practiceTasks?.count == (configurationVersion == "ja-short-v2" ? 1 : 2) && practiceTasks?.allSatisfy(\.isValid) == true
    }

    func task(id: String) -> ExperimentTask? { tasks.first { $0.taskID == id } }

    static func bundled(configurationVersion: String = "ja-short-v1") -> ExperimentTaskCatalog? {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: configurationVersion == "ja-short-v2" ? "independent_experiment_tasks" : "experiment_tasks", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(ExperimentTaskCatalog.self, from: data),
              catalog.isValid else { return nil }
        return catalog
    }
}

enum ExperimentTaskOutcome: String, Codable, CaseIterable, Identifiable {
    case completed, failed, aborted
    var id: String { rawValue }
}

enum ExperimentRecordState: String, Codable {
    case session1Ready = "session_1_ready"
    case session1Running = "session_1_running"
    case session1Questionnaire = "session_1_questionnaire"
    case session2Ready = "session_2_ready"
    case session2Running = "session_2_running"
    case session2Questionnaire = "session_2_questionnaire"
    case finalQuestionnaire = "final_questionnaire"
    case completed
    case exportPending = "export_pending"
    case exported
}

struct ExperimentQuestionnaire: Codable, Equatable {
    var fatigue: Int?
    var usability: Int?
    var preferredMethod: String?
    var comments: String?
}

enum ExperimentRepeatReason: String, Codable, CaseIterable, Identifiable {
    case technicalRestart = "technical_restart"
    case additionalMeasurement = "additional_measurement"
    var id: String { rawValue }
    var label: String {
        self == .technicalRestart ? "接続・機器の不具合による再測定" : "追加測定・習熟の確認"
    }
}

enum StudyPresentation {
    static let pcGuidance = "PCの評価画面を見てください。課題文・練習／本番の区別・開始／完了はPC画面を基準にします。このiPhoneには別の課題文を表示しません。"
    static func phonePrompt(method: ExperimentMethod, synchronizedPrompt: String) -> String {
        method == .assistiveInput ? synchronizedPrompt : ""
    }
}

struct ExperimentSessionRecord: Codable, Equatable, Identifiable {
    let sessionID: String
    let period: Int
    let method: ExperimentMethod
    let taskID: String
    let expectedCharacterCount: Int
    var startedAt: Date?
    var startedUptime: TimeInterval?
    var bootSessionEstimate: TimeInterval?
    var inputStoppedAt: Date? = nil
    var endedAt: Date?
    var durationSeconds: Double?
    var outcome: ExperimentTaskOutcome?
    var correctionCount: Int?
    var correctionMissingReason: String?
    var questionnaire: ExperimentQuestionnaire?
    var interrupted: Bool
    var timingInvalid: Bool
    var pcResults: ExperimentPCResults? = nil
    var synchronizationID: UUID? = nil
    var synchronizationRevision: Int? = nil
    var synchronizationConfirmed: Bool? = nil
    var attemptNumber: Int? = nil
    var repeatReason: ExperimentRepeatReason? = nil
    var effectiveAttemptNumber: Int { attemptNumber ?? 1 }
    var isPrimaryAttempt: Bool { effectiveAttemptNumber == 1 }
    var id: String { sessionID }

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id", period, method
        case taskID = "task_id", expectedCharacterCount = "expected_character_count"
        case startedAt = "start_timestamp_utc"
        case startedUptime = "started_uptime", bootSessionEstimate = "boot_session_estimate"
        case inputStoppedAt = "input_stopped_at_utc"
        case endedAt = "end_timestamp_utc"
        case durationSeconds = "duration_seconds", outcome
        case correctionCount = "correction_count"
        case correctionMissingReason = "correction_missing_reason"
        case questionnaire, interrupted, timingInvalid = "timing_invalid"
        case pcResults = "pc_results"
        case synchronizationID = "synchronization_id", synchronizationRevision = "synchronization_revision"
        case synchronizationConfirmed = "synchronization_confirmed"
        case attemptNumber = "attempt_number", repeatReason = "repeat_reason"
    }
}

struct ExperimentEvent: Codable, Equatable, Identifiable {
    let sequence: Int
    let eventID: UUID
    let timestamp: Date
    let elapsedMilliseconds: Int64?
    let sessionID: String?
    let taskID: String?
    let method: ExperimentMethod?
    let eventType: String
    let eventTarget: String
    let correlationID: UUID?
    let metadata: [String: String]
    var id: UUID { eventID }

    enum CodingKeys: String, CodingKey {
        case sequence = "event_sequence", eventID = "event_id"
        case timestamp = "timestamp_utc", elapsedMilliseconds = "elapsed_ms"
        case sessionID = "session_id", taskID = "task_id", method
        case eventType = "event_type", eventTarget = "event_target"
        case correlationID = "correlation_id", metadata
    }
}

struct ExperimentRecord: Codable, Identifiable {
    static let schemaVersion = 1
    static let experimentVersion = "2.4"
    var schemaVersion: Int
    let experimentVersion: String
    let configurationVersion: String
    let participantID: ParticipantID
    let assignment: ExperimentAssignment
    let createdAt: Date
    var updatedAt: Date
    var state: ExperimentRecordState
    var sessions: [ExperimentSessionRecord]
    var finalQuestionnaire: ExperimentQuestionnaire?
    var events: [ExperimentEvent]
    var exportStatus: String
    var previousAttempts: [ExperimentSessionRecord]? = nil
    var repeatReturnState: ExperimentRecordState? = nil
    var allSessionAttempts: [ExperimentSessionRecord] {
        ((previousAttempts ?? []) + sessions).sorted {
            $0.period == $1.period ? $0.effectiveAttemptNumber < $1.effectiveAttemptNumber : $0.period < $1.period
        }
    }
    var primarySessions: [ExperimentSessionRecord] {
        allSessionAttempts.filter(\.isPrimaryAttempt)
    }
    func events(for session: ExperimentSessionRecord) -> [ExperimentEvent] {
        events.filter { $0.sessionID == session.sessionID &&
            (Int($0.metadata["attempt_number"] ?? "1") ?? 0) == session.effectiveAttemptNumber }
    }
    var id: String { participantID.value }
    var isIndependent: Bool { configurationVersion == "ja-short-v2" }

    var isValid: Bool {
        let hasArchivedAttempts = !(previousAttempts ?? []).isEmpty
        guard (isIndependent ? schemaVersion == 3 : schemaVersion != 3),
              ((schemaVersion == Self.schemaVersion && !hasArchivedAttempts && sessions.allSatisfy { $0.isPrimaryAttempt }) ||
               (schemaVersion == 2 && hasArchivedAttempts) ||
               (schemaVersion == 3 && isIndependent && !hasArchivedAttempts && sessions.allSatisfy { $0.isPrimaryAttempt })), experimentVersion == Self.experimentVersion,
              !configurationVersion.isEmpty, sessions.count == 2,
              assignment.methods.count == 2, assignment.taskIDs.count == 2,
              assignment.expectedCharacterCounts.count == 2 else { return false }
        let expectedMethods: [ExperimentMethod] = participantID.isOdd
            ? [.conventional, .assistiveInput] : [.assistiveInput, .conventional]
        // Missing designVersion identifies original records; do not reinterpret existing assignments.
        guard assignment.designVersion == nil || assignment.designVersion == "counterbalanced_4_group_v1" || assignment.designVersion == "ja_4genre_v1" else { return false }
        let aFirst = assignment.designVersion == nil ? participantID.isOdd : ((participantID.number - 1) / 2) % 2 == 0
        let expectedTasks = aFirst ? ["task_a", "task_b"] : ["task_b", "task_a"]
        guard assignment.methods == expectedMethods, assignment.taskIDs == expectedTasks,
              assignment.expectedCharacterCounts.allSatisfy({ $0 > 0 }) else { return false }
        if assignment.designVersion == "ja_4genre_v1" {
            guard ["ja-short-v1", "ja-short-v2"].contains(configurationVersion), assignment.trialTaskIDs?.count == 2 else { return false }
            for index in 0..<2 {
                let setID = expectedTasks[index] == "task_a" ? "a" : "b"
                guard assignment.trialTaskIDs?[index] == ExperimentAssignment.orderedTaskIDs(
                    participant: participantID, period: index, setID: setID) else { return false }
                if let results = sessions[index].pcResults {
                    guard results.matches(record: self, index: index) else { return false }
                }
            }
        } else if assignment.trialTaskIDs != nil || sessions.contains(where: { $0.pcResults != nil }) { return false }
        for index in 0..<2 {
            let session = sessions[index]
            guard session.period == index + 1, session.sessionID == "session_\(index + 1)",
                  session.method == expectedMethods[index], session.taskID == expectedTasks[index],
                  session.expectedCharacterCount == assignment.expectedCharacterCounts[index],
                  session.correctionCount.map({ $0 >= 0 }) ?? true,
                  session.durationSeconds.map({ $0 >= 0 }) ?? true,
                  session.questionnaire.map({ (0...10).contains($0.fatigue ?? -1) &&
                      (0...10).contains($0.usability ?? -1) }) ?? true else { return false }
        }
        guard primarySessions.count == 2 else { return false }
        for session in allSessionAttempts {
            guard (1...1_000_000).contains(session.effectiveAttemptNumber),
                  (session.isPrimaryAttempt && session.repeatReason == nil) ||
                  (!session.isPrimaryAttempt && session.repeatReason != nil),
                  (1...2).contains(session.period),
                  session.sessionID == "session_\(session.period)",
                  session.method == assignment.methods[session.period - 1],
                  session.taskID == assignment.taskIDs[session.period - 1],
                  session.expectedCharacterCount == assignment.expectedCharacterCounts[session.period - 1],
                  session.durationSeconds.map({ $0.isFinite && $0 >= 0 }) ?? true,
                  session.questionnaire.map({ (0...10).contains($0.fatigue ?? -1) && (0...10).contains($0.usability ?? -1) }) ?? true else { return false }
            if let result = session.pcResults {
                guard result.matches(record: self, index: session.period - 1, session: session) else { return false }
            }
        }
        for period in 1...2 {
            let numbers = allSessionAttempts.filter { $0.period == period }.map(\.effectiveAttemptNumber)
            guard numbers == Array(1...numbers.count) else { return false }
        }
        if let previousAttempts, !previousAttempts.isEmpty {
            guard assignment.designVersion == "ja_4genre_v1",
                  previousAttempts.allSatisfy({ $0.endedAt != nil && $0.questionnaire != nil }) else { return false }
        }
        return events.enumerated().allSatisfy { $0.element.sequence == $0.offset + 1 &&
            !$0.element.eventType.isEmpty && !$0.element.eventTarget.isEmpty }
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version", experimentVersion = "experiment_version"
        case configurationVersion = "configuration_version", participantID = "participant_id"
        case assignment, createdAt = "created_at_utc", updatedAt = "updated_at_utc"
        case state, sessions, finalQuestionnaire = "final_questionnaire"
        case events, exportStatus = "export_status"
        case previousAttempts = "previous_attempts", repeatReturnState = "repeat_return_state"
    }

    init(participantID: ParticipantID, assignment: ExperimentAssignment,
         configurationVersion: String, now: Date = Date()) {
        schemaVersion = configurationVersion == "ja-short-v2" ? 3 : Self.schemaVersion
        experimentVersion = Self.experimentVersion
        self.configurationVersion = configurationVersion
        self.participantID = participantID
        self.assignment = assignment
        createdAt = now; updatedAt = now
        state = .session1Ready
        sessions = (0..<2).map { period in
            ExperimentSessionRecord(sessionID: "session_\(period + 1)", period: period + 1,
                                    method: assignment.methods[period], taskID: assignment.taskIDs[period],
                                    expectedCharacterCount: assignment.expectedCharacterCounts[period],
                                    startedAt: nil, startedUptime: nil, bootSessionEstimate: nil, endedAt: nil,
                                    durationSeconds: nil, outcome: nil, correctionCount: nil,
                                    correctionMissingReason: nil, questionnaire: nil, interrupted: false,
                                    timingInvalid: false)
        }
        finalQuestionnaire = nil; events = []; exportStatus = "not_exported"
    }
}
