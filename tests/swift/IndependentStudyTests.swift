import XCTest
@testable import VirtualKeyboardCore

final class IndependentStudyTests: XCTestCase {
    private struct Fixture: Decodable {
        let catalogSignature: String
        let results: [ExperimentPCResults]
        enum CodingKeys: String, CodingKey { case catalogSignature = "catalog_signature", results }
    }
    private func fixture() throws -> Fixture {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/independent_study.json")
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }
    @MainActor private func makeStore() throws -> ExperimentStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = ExperimentStore(directory: directory)
        try store.create(participantID: "P001", catalog: XCTUnwrap(ExperimentTaskCatalog.bundled(configurationVersion: "ja-short-v2")))
        return store
    }

    @MainActor func testOnePracticeNewSchemaAndSharedSignature() throws {
        let store = try makeStore()
        let record = try XCTUnwrap(store.record(for: "P001"))
        let catalog = try XCTUnwrap(ExperimentTaskCatalog.bundled(configurationVersion: "ja-short-v2"))
        XCTAssertEqual(catalog.practiceTasks?.count, 1)
        XCTAssertEqual(record.schemaVersion, 3)
        XCTAssertTrue(record.isValid)
        XCTAssertEqual(catalog.studySignature(taskIDs: record.assignment.trialTaskIDs![0]), try fixture().catalogSignature)
        XCTAssertThrowsError(try store.startSession(participantID: "P001"))
        XCTAssertThrowsError(try store.prepareRepeat(participantID: "P001", sessionID: "session_1", reason: .technicalRestart))
    }

    func testReconciliationEncodingRetainsExplicitNullsAndCanonicalIdentity() throws {
        var result = try fixture().results[0]
        result.measurementID = UUID(uuidString: "ABCDEF01-2222-4333-8444-555555555551")
        let encoded = try JSONEncoder().encode(result)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(object["measurement_id"] as? String, "abcdef01-2222-4333-8444-555555555551")
        let rows = try XCTUnwrap(object["trials"] as? [[String: Any]])
        XCTAssertTrue(rows[0]["correction_missing_reason"] is NSNull)
        XCTAssertEqual(Set(rows[0].keys), Set(["task_id", "position", "genre", "outcome", "duration_seconds",
            "expected_character_count", "response_character_count", "substitutions", "deletions", "insertions",
            "correction_count", "correction_missing_reason"]))
        result.startTimestampUTC = nil
        let withoutStart = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
        XCTAssertTrue(withoutStart["start_timestamp_utc"] is NSNull)
        XCTAssertEqual(try JSONDecoder().decode(ExperimentPCResults.self, from: encoded).measurementID, result.measurementID)
    }

    @MainActor func testResultsImportWithoutLocalStartAndQuestionnairesDoNotBlockOtherMethod() throws {
        let store = try makeStore()
        let results = try fixture().results
        try store.acceptIndependentResults(participantID: "P001", results: results[0])
        try store.acceptIndependentResults(participantID: "P001", results: results[0])
        XCTAssertEqual(store.record(for: "P001")?.sessions[0].durationSeconds, 40)
        XCTAssertEqual(store.record(for: "P001")?.sessions[0].pcResults?.inputSpeedCPM, 145.5)
        // No conventional questionnaire or receipt is needed to request the other method.
        try store.startIndependentSession(participantID: "P001", sessionID: "session_2")
        let started = try XCTUnwrap(store.record(for: "P001")?.sessions[1])
        XCTAssertNotNil(started.synchronizationID)
        XCTAssertThrowsError(try store.startIndependentSession(participantID: "P001", sessionID: "session_2"))
        try store.noteIndependentState(participantID: "P001", sessionID: "session_2",
                                      measurementID: XCTUnwrap(results[1].measurementID), revision: 10)
        try store.acceptIndependentResults(participantID: "P001", results: results[1])
        // Questionnaires can be filled for either completed method; final questionnaire waits for both.
        try store.saveIndependentQuestionnaire(participantID: "P001", sessionID: "session_2", fatigue: 2, usability: 8)
        XCTAssertNotEqual(store.record(for: "P001")?.state, .finalQuestionnaire)
        try store.saveIndependentQuestionnaire(participantID: "P001", sessionID: "session_1", fatigue: 3, usability: 7)
        XCTAssertEqual(store.record(for: "P001")?.state, .finalQuestionnaire)
        try store.saveFinalQuestionnaire(participantID: "P001", preference: "assistive_input", comments: nil)
        let completed = try XCTUnwrap(store.record(for: "P001"))
        XCTAssertTrue(completed.isValid)
        XCTAssertThrowsError(try store.startIndependentSession(participantID: "P001", sessionID: "session_2"))
        for status in ["mail_cancelled", "mail_draft", "mail_failed", "mail_queued"] {
            try store.recordMailStatus(participantID: "P001", status: status)
            XCTAssertEqual(store.record(for: "P001")?.exportStatus, status)
            XCTAssertEqual(store.record(for: "P001")?.sessions, completed.sessions)
        }
        let record = try XCTUnwrap(store.record(for: "P001"))
        XCTAssertEqual(record.events.filter { $0.eventType == "pc_results_imported" }.count, 2)
        let csv = ExperimentExporter.trialCSV(record)
        XCTAssertEqual(csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }.count, 9)
        XCTAssertTrue(ExperimentExporter.summary(for: record).contains("Initial-use performance"))
    }

    @MainActor func testConflictingResultsAndIdentityCannotOverwrite() throws {
        let store = try makeStore()
        let original = try fixture().results[0]
        try store.acceptIndependentResults(participantID: "P001", results: original)
        var modified = original
        modified.measurementID = UUID()
        XCTAssertThrowsError(try store.acceptIndependentResults(participantID: "P001", results: modified))
        modified = original; modified.startTimestampUTC = "invalid"
        XCTAssertThrowsError(try store.acceptIndependentResults(participantID: "P001", results: modified))
        XCTAssertEqual(store.record(for: "P001")?.sessions[0].pcResults, original)
        XCTAssertEqual(store.record(for: "P001")?.sessions[1].endedAt, nil)
    }

    @MainActor func testLostTrialIsMissingAndNotAnEmptyScoredAnswer() throws {
        let store = try makeStore()
        let encoder = JSONEncoder()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(try fixture().results[0])) as? [String: Any])
        var trials = try XCTUnwrap(object["trials"] as? [[String: Any]])
        for index in 1..<4 {
            for key in ["duration_seconds", "response_character_count", "substitutions", "deletions", "insertions", "correction_count"] {
                trials[index][key] = NSNull()
            }
            trials[index]["outcome"] = index == 1 ? "aborted" : "not_started"
            trials[index]["measurement_missing_reason"] = index == 1 ? "interrupted_state_lost" : "not_started"
            trials[index]["correction_missing_reason"] = "not_observed"
        }
        object["trials"] = trials
        let result = try JSONDecoder().decode(ExperimentPCResults.self, from: JSONSerialization.data(withJSONObject: object))
        try store.acceptIndependentResults(participantID: "P001", results: result)
        XCTAssertNil(result.durationSeconds)
        XCTAssertNil(result.inputSpeedCPM)
        XCTAssertEqual(result.scoredTrialCount, 1)
        XCTAssertEqual(result.outcome, .aborted)
        XCTAssertTrue(ExperimentExporter.trialCSV(try XCTUnwrap(store.record(for: "P001"))).contains("interrupted_state_lost"))
        XCTAssertThrowsError(try store.prepareRepeat(participantID: "P001", sessionID: "session_1", reason: .technicalRestart))
    }

    @MainActor func testCoordinatorBootstrapsAndStatusDoesNotStartUnrequestedTest() throws {
        let store = try makeStore()
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        session.start()
        transport.onPeerVersion?(PeerVersionInfo(protocolVersion: 2, specificationVersion: nil,
            applicationVersion: nil, buildNumber: nil, platform: "macOS", capabilities: ["study_sync_v1", "study_independent_v1"]))
        let model = KeyboardModel(session: session, logger: RecordingLogger())
        let sync = StudySynchronizer(model: model, store: store)
        for status in ["registered", "initialized", "not_started"] {
            sync.tick()
            let request = try XCTUnwrap(transport.sent.last)
            XCTAssertEqual(request.payload.configurationVersion, "ja-short-v2")
            XCTAssertEqual(request.payload.action, status == "registered" ? "register" : status == "initialized" ? "initialize" : "status")
            transport.onStudyState?(StudyStateMessage(id: request.id, type: "studyState", payload: .init(
                syncID: try XCTUnwrap(request.payload.syncID), revision: 1, stage: "ready", taskID: nil,
                acknowledged: false, cancelled: false, confirmed: false, results: nil,
                independent: IndependentStudyInfo(participantID: "P001", sessionID: "session_1", configurationVersion: "ja-short-v2", status: status))))
            transport.ack(request.id)
        }
        XCTAssertTrue(store.record(for: "P001")?.sessions.allSatisfy { $0.startedAt == nil } == true)
    }

    @MainActor func testOrdinaryConnectionWithoutExperimentOptInDoesNotInitializePC() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExperimentStore(directory: directory)
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        session.start()
        transport.onPeerVersion?(PeerVersionInfo(protocolVersion: 2, specificationVersion: nil,
            applicationVersion: nil, buildNumber: nil, platform: "macOS", capabilities: ["study_sync_v1", "study_independent_v1"]))
        let model = KeyboardModel(session: session, logger: RecordingLogger())
        let sync = StudySynchronizer(model: model, store: store)
        sync.tick()
        XCTAssertTrue(transport.sent.isEmpty)
        XCTAssertFalse(model.experimentTextMode)
        XCTAssertFalse(model.experimentInputBlocked)
    }

    @MainActor func testExplicitStartScopesInputAndImportsResultsBeforeReceipt() throws {
        let store = try makeStore()
        let results = try fixture().results
        try store.acceptIndependentResults(participantID: "P001", results: results[0])
        try store.startIndependentSession(participantID: "P001", sessionID: "session_2")
        let id = try XCTUnwrap(store.record(for: "P001")?.sessions[1].synchronizationID)
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        session.start()
        transport.onPeerVersion?(PeerVersionInfo(protocolVersion: 2, specificationVersion: nil,
            applicationVersion: nil, buildNumber: nil, platform: "macOS", capabilities: ["study_sync_v1", "study_independent_v1"]))
        let model = KeyboardModel(session: session, logger: RecordingLogger())
        let sync = StudySynchronizer(model: model, store: store)
        func deliver(_ request: OutgoingMessage, status: String, revision: Int = 1,
                     acknowledged: Bool = false, result: ExperimentPCResults? = nil, confirmed: Bool = false) throws {
            let responseID = result?.measurementID ?? (status.hasPrefix("practice") ? id : request.payload.syncID)
            transport.onStudyState?(StudyStateMessage(id: request.id, type: "studyState", payload: .init(
                syncID: try XCTUnwrap(responseID),
                revision: revision, stage: result != nil ? "done" : status.hasPrefix("practice") ? status : "ready",
                taskID: status.hasPrefix("practice") ? "practice_1" : nil, acknowledged: acknowledged,
                cancelled: false, confirmed: confirmed, results: result,
                independent: IndependentStudyInfo(participantID: "P001", sessionID: request.payload.sessionID!,
                    configurationVersion: "ja-short-v2", status: status))))
            transport.ack(request.id)
        }
        for _ in 0..<8 {
            sync.tick()
            XCTAssertTrue(model.experimentInputBlocked) // Including the bootstrap and restart gap.
            let request = try XCTUnwrap(transport.sent.last)
            if request.payload.action == "start" {
                try deliver(request, status: "practice_running", revision: 2, acknowledged: false)
                break
            }
            if request.payload.action == "register" { try deliver(request, status: "registered") }
            else if request.payload.action == "initialize" { try deliver(request, status: "initialized") }
            else { try deliver(request, status: "done", result: results[0], confirmed: true) }
        }
        sync.tick()
        var request = try XCTUnwrap(transport.sent.last)
        try deliver(request, status: "practice_running", revision: 2, acknowledged: true)
        model.text = "合成入力"
        XCTAssertTrue(model.canSend)
        model.sendText()
        let input = try XCTUnwrap(transport.sent.last)
        XCTAssertEqual(input.type, .studyInput)
        XCTAssertEqual(input.payload.syncID, id)
        XCTAssertEqual(input.payload.taskID, "practice_1")
        transport.ack(input.id)
        sync.tick()
        request = try XCTUnwrap(transport.sent.last)
        var final = results[1]; final.measurementID = id
        try deliver(request, status: "done", revision: 10, result: final)
        XCTAssertEqual(store.record(for: "P001")?.sessions[1].pcResults, final)
        XCTAssertNotEqual(store.record(for: "P001")?.sessions[1].synchronizationConfirmed, true)
        XCTAssertFalse(model.experimentTextMode)
        XCTAssertNil(session.studyInputContext)
        XCTAssertEqual(store.record(for: "P001")?.events.filter { $0.eventType == "pc_results_imported" }.count, 2)
        XCTAssertTrue(store.record(for: "P001")?.events.contains { $0.sessionID == "session_2" && $0.eventType.hasPrefix("text_send_") } == true)
    }
}
