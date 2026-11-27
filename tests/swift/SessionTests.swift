import XCTest
@testable import VirtualKeyboardCore

@MainActor final class FakeTransport: Transport {
    var onConnectionChange: ((ConnectionState) -> Void)?
    var onAck: ((AckMessage) -> Void)?
    var onStatus: ((String?) -> Void)?
    var onPeerVersion: ((PeerVersionInfo?) -> Void)?
    var onStudyState: ((StudyStateMessage) -> Void)?
    var onClipboardText: ((ClipboardTextMessage) -> Void)?
    var connectedPeerID: UUID? = UUID()
    var trustedPeerID: UUID?
    var sent: [OutgoingMessage] = []
    var autoComplete = true
    var pendingCompletion: ((Result<Void, SendFailure>) -> Void)?
    func start() { onConnectionChange?(.connected) }
    func stop() { onConnectionChange?(.disconnected) }
    func cancelPending() {}
    func send(_ message: OutgoingMessage, completion: @escaping (Result<Void, SendFailure>) -> Void) {
        sent.append(message); pendingCompletion = completion
        if autoComplete { completion(.success(())) }
    }
    func ack(_ id: UUID, status: String = "success") {
        onAck?(AckMessage(id: id, type: "ack", status: status, error: status == "error" ? "INPUT_FAILED" : nil))
    }
}

@MainActor final class FakeScheduler: SessionScheduler {
    final class Token: Cancellation {
        var cancelled = false
        let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        func cancel() { cancelled = true }
    }
    var tokens: [Token] = []
    var delays: [TimeInterval] = []
    func schedule(after seconds: TimeInterval, action: @escaping () -> Void) -> Cancellation {
        let token = Token(action); tokens.append(token); delays.append(seconds); return token
    }
    func fire() {
        let pending = tokens; tokens.removeAll()
        for token in pending where !token.cancelled { token.action() }
    }
}

@MainActor final class RecordingLogger: EventLogging {
    var events: [OperationEvent] = []
    func record(_ event: OperationEvent) { events.append(event) }
}

final class SessionTests: XCTestCase {
    @MainActor func testACKTimeoutStartsOnlyAfterTransportFinishes() async {
        let transport = FakeTransport(); transport.autoComplete = false
        let clock = FakeScheduler()
        let session = SessionManager(transport: transport, scheduler: clock, logger: RecordingLogger())
        session.start(); session.enqueue(.text("long text"))
        XCTAssertEqual(clock.delays, [60])
        transport.pendingCompletion?(.success(()))
        XCTAssertEqual(clock.delays, [60, 2])
        transport.ack(transport.sent[0].id); clock.fire()
        XCTAssertEqual(transport.sent.count, 1)
    }

    @MainActor func testShortcutStageDiagnosticsAcrossDelayedRetryAndDisconnect() async throws {
        let transport = FakeTransport(); transport.autoComplete = false
        let clock = FakeScheduler(); let logger = RecordingLogger()
        let session = SessionManager(transport: transport, scheduler: clock, logger: logger)
        session.start()
        let message = OutgoingMessage.command(.backspace)
        session.enqueue(message)
        XCTAssertEqual(logger.events.last?.queue_depth, 1)
        XCTAssertNotNil(logger.events.last?.queue_wait_ms)
        transport.pendingCompletion?(.success(()))
        clock.fire()
        XCTAssertEqual(transport.sent.map(\.id), [message.id, message.id])
        transport.pendingCompletion?(.success(()))
        transport.onConnectionChange?(.reconnecting)
        clock.fire()
        XCTAssertFalse(session.isSending)
        let encoded = String(decoding: try JSONEncoder().encode(logger.events), as: UTF8.self)
        XCTAssertFalse(encoded.contains("backspace"))
        XCTAssertTrue(logger.events.contains { $0.event_type == "send_retry" })
        XCTAssertTrue(logger.events.contains { $0.event_type == "send_failed" && $0.ble_send_ms != nil })
    }

    @MainActor func testDuplicateConnectionEventAndLateCallbackAreIgnored() async {
        let transport = FakeTransport(); transport.autoComplete = false
        let clock = FakeScheduler()
        let session = SessionManager(transport: transport, scheduler: clock, logger: RecordingLogger())
        session.start(); session.enqueue(.text("draft"))
        transport.onConnectionChange?(.connected)
        XCTAssertEqual(transport.sent.count, 1)
        let staleCallback = transport.pendingCompletion
        transport.onConnectionChange?(.reconnecting)
        staleCallback?(.success(()))
        XCTAssertEqual(clock.delays.last, 15)
        clock.fire(); XCTAssertFalse(session.isSending)
    }

    @MainActor func testQueueWaitsForMatchingACK() async {
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        session.start()
        let first = OutgoingMessage.text("日本語"); let second = OutgoingMessage.command(.copy)
        var completed = false
        session.enqueue(first) { _ in completed = true }; session.enqueue(second)
        XCTAssertEqual(transport.sent, [first]); XCTAssertFalse(completed)
        transport.ack(UUID()); XCTAssertEqual(transport.sent.count, 1)
        transport.ack(first.id); XCTAssertTrue(completed); XCTAssertEqual(transport.sent, [first, second])
        transport.ack(second.id); XCTAssertFalse(session.isSending)
    }

    @MainActor func testTimeoutRetriesTwiceWithSameID() async {
        let transport = FakeTransport(); let clock = FakeScheduler()
        let session = SessionManager(transport: transport, scheduler: clock, logger: RecordingLogger())
        session.start(); var error: SendFailure?
        let message = OutgoingMessage.text("retained draft")
        session.enqueue(message) { if case .failure(let failure) = $0 { error = failure } }
        XCTAssertEqual(clock.delays.last, 2)
        clock.fire(); clock.fire(); clock.fire()
        XCTAssertEqual(transport.sent.map(\.id), [message.id, message.id, message.id])
        XCTAssertEqual(error, .timeout); XCTAssertFalse(session.isSending)
    }

    @MainActor func testFinalShortcutTimeoutDropsQueuedShortcutsWithoutReplaying() async throws {
        let transport = FakeTransport(); let clock = FakeScheduler(); let logger = RecordingLogger()
        let session = SessionManager(transport: transport, scheduler: clock, logger: logger)
        session.start()
        let first = OutgoingMessage.command(.backspace)
        let second = OutgoingMessage.command(.backspace)
        var results: [SendFailure] = []
        session.enqueue(first) { if case .failure(let error) = $0 { results.append(error) } }
        session.enqueue(second) { if case .failure(let error) = $0 { results.append(error) } }
        clock.fire(); clock.fire(); clock.fire()
        XCTAssertEqual(transport.sent.map(\.id), [first.id, first.id, first.id])
        XCTAssertEqual(results, [.timeout, .timeout])
        XCTAssertFalse(session.isSending)
        let encoded = String(decoding: try JSONEncoder().encode(logger.events), as: UTF8.self)
        XCTAssertFalse(encoded.contains("backspace"))
        XCTAssertNotNil(logger.events.first(where: { $0.event_type == "send_started" })?.queue_depth)
        XCTAssertNotNil(logger.events.first(where: { $0.event_type == "send_failed" })?.ble_send_ms)
    }

    @MainActor func testRapidShortcutsStayOrderedWhenAcknowledged() async {
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        session.start()
        let messages = [OutgoingMessage.command(.backspace), .command(.cursorLeft), .command(.backspace)]
        messages.forEach { session.enqueue($0) }
        XCTAssertEqual(transport.sent.map(\.id), [messages[0].id])
        for message in messages { transport.ack(message.id) }
        XCTAssertEqual(transport.sent.map(\.id), messages.map(\.id))
    }

    @MainActor func testReconnectRetainsCurrentIDAndDropsQueuedShortcuts() async {
        let transport = FakeTransport(); let clock = FakeScheduler()
        let session = SessionManager(transport: transport, scheduler: clock, logger: RecordingLogger())
        session.start(); let message = OutgoingMessage.text("hello")
        session.enqueue(message)
        var dropped = false
        session.enqueue(.command(.paste)) { if case .failure = $0 { dropped = true } }
        transport.onConnectionChange?(.reconnecting)
        XCTAssertTrue(dropped); XCTAssertEqual(clock.delays.last, 15)
        transport.onConnectionChange?(.connected)
        XCTAssertEqual(transport.sent.map(\.id), [message.id, message.id])
        transport.ack(message.id); clock.fire(); XCTAssertFalse(session.isSending)
    }

    @MainActor func testErrorACKCompletesWithoutRetryAndLogsNoText() async throws {
        let transport = FakeTransport(); let logger = RecordingLogger()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: logger)
        session.start(); let message = OutgoingMessage.text("PRIVATE SENTENCE")
        var failed = false
        session.enqueue(message) { if case .failure = $0 { failed = true } }
        transport.ack(message.id, status: "error")
        XCTAssertTrue(failed); XCTAssertEqual(transport.sent.count, 1)
        let data = try JSONEncoder().encode(logger.events)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("PRIVATE SENTENCE"))
    }

    @MainActor func testTrustedPeerPinningAndRevocationPersists() async {
        let name = "VirtualKeyboardTests.\(UUID())"
        let preferences = UserDefaults(suiteName: name)!
        defer { preferences.removePersistentDomain(forName: name) }
        let transport = FakeTransport()
        let peerID = UUID()
        transport.connectedPeerID = peerID
        let logger = RecordingLogger()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(),
                                     logger: logger, preferences: preferences)
        XCTAssertNil(session.trustedPeerID)
        XCTAssertFalse(session.pinConnectedPeer())
        session.start()
        XCTAssertTrue(session.pinConnectedPeer())
        XCTAssertEqual(session.trustedPeerID, peerID)
        XCTAssertEqual(transport.trustedPeerID, peerID)
        XCTAssertTrue(session.isPeerAuthorized(peerID))
        XCTAssertFalse(session.isPeerAuthorized(UUID()))

        let reloadedTransport = FakeTransport()
        let reloaded = SessionManager(transport: reloadedTransport, scheduler: FakeScheduler(),
                                      logger: logger, preferences: preferences)
        XCTAssertEqual(reloaded.trustedPeerID, peerID)
        XCTAssertEqual(reloadedTransport.trustedPeerID, peerID)

        reloaded.revokeTrustedPeer()
        XCTAssertNil(reloaded.trustedPeerID)
        XCTAssertNil(reloadedTransport.trustedPeerID)
        XCTAssertTrue(reloaded.isPeerAuthorized(UUID()))
    }
}
