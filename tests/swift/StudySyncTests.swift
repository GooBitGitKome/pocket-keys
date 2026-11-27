import XCTest
@testable import VirtualKeyboardCore

final class StudySyncTests: XCTestCase {
    private func fixture(_ name: String) throws -> [String: Any] {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/\(name).json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any])
    }

    func testSharedCatalogSignatureAndStateDecoding() throws {
        let fixture = try fixture("study_sync")
        let request = try JSONDecoder().decode(OutgoingMessage.self,
            from: JSONSerialization.data(withJSONObject: try XCTUnwrap(fixture["request"])))
        let state = try JSONDecoder().decode(StudyStateMessage.self,
            from: JSONSerialization.data(withJSONObject: try XCTUnwrap(fixture["state"])))
        let catalog = try XCTUnwrap(ExperimentTaskCatalog.bundled())
        let assignment = try ExperimentAssignment(participant: ParticipantID("P002"), catalog: catalog)
        XCTAssertEqual(request.payload.catalogSignature, catalog.studySignature(taskIDs: try XCTUnwrap(assignment.trialTaskIDs?[0])))
        XCTAssertTrue(state.isValid)
        XCTAssertEqual(state.payload.taskID, "practice_1")
    }

    func testSharedRepeatContractIncludesAttemptNumber() throws {
        let data = try fixture("study_sync")
        let message = try JSONDecoder().decode(OutgoingMessage.self,
            from: JSONSerialization.data(withJSONObject: try XCTUnwrap(data["repeat_request"])))
        XCTAssertEqual(message.payload.attemptNumber, 2)
        let result = try JSONDecoder().decode(ExperimentPCResults.self,
            from: JSONSerialization.data(withJSONObject: try XCTUnwrap(data["repeat_results"])))
        XCTAssertEqual(result.attemptNumber, 2)
    }

    @MainActor private func connect(_ transport: FakeTransport, _ session: SessionManager) {
        session.start()
        transport.onPeerVersion?(PeerVersionInfo(protocolVersion: 2, specificationVersion: "2.7",
            applicationVersion: "2.7.0", buildNumber: nil, platform: "macOS", capabilities: ["study_sync_v1"]))
    }

    @MainActor private func deliver(_ transport: FakeTransport, message: OutgoingMessage,
                                   stage: String, revision: Int, taskID: String?, acknowledged: Bool,
                                   confirmed: Bool = false, results: ExperimentPCResults? = nil) throws {
        let state = StudyStateMessage(id: message.id, type: "studyState", payload: .init(
            syncID: try XCTUnwrap(message.payload.syncID), revision: revision, stage: stage, taskID: taskID,
            acknowledged: acknowledged, cancelled: false, confirmed: confirmed, results: results))
        transport.onStudyState?(state)
        transport.ack(message.id)
    }

    @MainActor func testInputRemainsBlockedUntilMatchingPhaseAndReconnectAreConfirmed() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExperimentStore(directory: directory)
        try store.create(participantID: "P002", catalog: XCTUnwrap(ExperimentTaskCatalog.bundled()))
        try store.startSession(participantID: "P002")
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        connect(transport, session)
        let model = KeyboardModel(session: session, logger: RecordingLogger())
        let sync = StudySynchronizer(model: model, store: store)
        sync.tick()
        XCTAssertTrue(model.experimentInputBlocked)
        let first = try XCTUnwrap(transport.sent.last)
        XCTAssertEqual(first.type, .studySync)
        try deliver(transport, message: first, stage: "practice_running", revision: 2, taskID: "practice_1", acknowledged: false)
        XCTAssertTrue(model.experimentInputBlocked)
        sync.tick()
        let second = try XCTUnwrap(transport.sent.last)
        XCTAssertEqual(second.payload.revision, 2)
        try deliver(transport, message: second, stage: "practice_running", revision: 2, taskID: "practice_1", acknowledged: true)
        model.text = "同期入力"
        XCTAssertTrue(model.canSend)
        model.sendText()
        let input = try XCTUnwrap(transport.sent.last)
        XCTAssertEqual(input.type, .studyInput)
        XCTAssertEqual(input.payload.revision, 2)
        XCTAssertEqual(input.payload.syncID, store.record(for: "P002")?.sessions[0].synchronizationID)
        XCTAssertEqual(input.payload.taskID, "practice_1")
        transport.ack(input.id)
        XCTAssertTrue(model.text.isEmpty)
        transport.onConnectionChange?(.reconnecting)
        sync.tick()
        XCTAssertTrue(model.experimentInputBlocked)
        XCTAssertNil(session.studyInputContext)
        transport.onConnectionChange?(.connected)
        transport.onPeerVersion?(PeerVersionInfo(protocolVersion: 2, specificationVersion: nil,
            applicationVersion: nil, buildNumber: nil, platform: "macOS", capabilities: ["study_sync_v1"]))
        sync.tick()
        let resumed = try XCTUnwrap(transport.sent.last)
        XCTAssertEqual(resumed.payload.revision, 2)
        try deliver(transport, message: resumed, stage: "practice_running", revision: 2, taskID: "practice_1", acknowledged: true)
        XCTAssertFalse(model.experimentInputBlocked)
    }

    @MainActor func testAggregateResponseHasLongerDeadlineWithoutChangingNormalInput() {
        let transport = FakeTransport()
        let clock = FakeScheduler()
        let session = SessionManager(transport: transport, scheduler: clock, logger: RecordingLogger())
        session.start()
        let message = OutgoingMessage(id: UUID(), type: .studySync, payload: MessagePayload(action: "poll"))
        session.enqueue(message)
        XCTAssertEqual(clock.delays.last, 30)
        transport.ack(message.id)
        let text = OutgoingMessage.text("normal")
        session.enqueue(text)
        XCTAssertEqual(clock.delays.last, 2)
        transport.ack(text.id)
    }

    @MainActor func testOnlyOneSynchronizedSessionCanBeActive() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExperimentStore(directory: directory)
        let catalog = try XCTUnwrap(ExperimentTaskCatalog.bundled())
        try store.create(participantID: "P001", catalog: catalog)
        try store.create(participantID: "P002", catalog: catalog)
        try store.startSession(participantID: "P001")
        XCTAssertThrowsError(try store.startSession(participantID: "P002"))
        XCTAssertNil(store.record(for: "P002")?.sessions[0].startedAt)
    }

    @MainActor func testAutomaticResultsPersistBeforeReceiptAndResumeReceiptAfterRestart() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ExperimentStore(directory: directory)
        try store.create(participantID: "P001", catalog: XCTUnwrap(ExperimentTaskCatalog.bundled()))
        try store.startSession(participantID: "P001")
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        connect(transport, session)
        let model = KeyboardModel(session: session, logger: RecordingLogger())
        let sync = StudySynchronizer(model: model, store: store)
        let result = try JSONDecoder().decode(ExperimentPCResults.self,
            from: JSONSerialization.data(withJSONObject: try XCTUnwrap(fixture("japanese_study")["pc_results"])))
        sync.tick()
        try deliver(transport, message: XCTUnwrap(transport.sent.last), stage: "done", revision: 8,
                    taskID: nil, acknowledged: false, results: result)
        XCTAssertEqual(store.record(for: "P001")?.state, .session1Questionnaire)
        XCTAssertEqual(store.record(for: "P001")?.sessions[0].pcResults, result)
        XCTAssertEqual(store.record(for: "P001")?.sessions[0].durationSeconds, 100)
        XCTAssertTrue(model.experimentInputBlocked)
        // Simulate app restart between durable import and PC's receipt acknowledgement.
        let restored = ExperimentStore(directory: directory)
        let transport2 = FakeTransport()
        let session2 = SessionManager(transport: transport2, scheduler: FakeScheduler(), logger: RecordingLogger())
        connect(transport2, session2)
        let model2 = KeyboardModel(session: session2, logger: RecordingLogger())
        let sync2 = StudySynchronizer(model: model2, store: restored)
        sync2.tick()
        let receipt = try XCTUnwrap(transport2.sent.last)
        XCTAssertEqual(receipt.payload.action, "received")
        XCTAssertEqual(receipt.payload.revision, 8)
        try deliver(transport2, message: receipt, stage: "done", revision: 8, taskID: nil,
                    acknowledged: true, confirmed: true, results: nil)
        XCTAssertEqual(restored.record(for: "P001")?.sessions[0].synchronizationConfirmed, true)
        XCTAssertEqual(restored.record(for: "P001")?.events.filter { $0.eventType == "pc_results_imported" }.count, 1)
        XCTAssertFalse(model2.experimentInputBlocked)
        XCTAssertEqual(ExperimentStore(directory: directory).record(for: "P001")?.sessions[0].synchronizationConfirmed, true)
    }
}
