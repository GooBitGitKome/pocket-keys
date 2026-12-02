import Foundation
import Combine

@MainActor final class SessionManager: ObservableObject {
    @Published private(set) var connectionState: ConnectionState = .disconnected
    @Published private(set) var isSending = false
    @Published private(set) var lastError: String?
    @Published private(set) var connectionDetail: String?
    @Published private(set) var receiverVersion: PeerVersionInfo?
    @Published private(set) var trustedPeerID: UUID?
    var connectedPeerID: UUID? { transport.connectedPeerID }
    var onStudyState: ((StudyStateMessage) -> Void)?
    var studyInputContext: StudyInputContext?
    var onClipboardText: ((ClipboardTextMessage) -> Void)?
    var experimentEventHandler: ((String, String?, UUID?, [String: String]) -> Void)?
    private struct Pending {
        let message: OutgoingMessage
        let completion: (Result<Void, SendFailure>) -> Void
        let started: Date
        let enqueuedAt: TimeInterval
        let queueDepth: Int
        var queueWaitMs: Int?
        let skipsAck: Bool
        var retryCount = 0
    }
    private let transport: Transport
    private let scheduler: SessionScheduler
    private let logger: EventLogging
    private let preferences: UserDefaults
    private static let trustedPeerKey = "trustedCentralID"
    private var queue: [Pending] = []
    private var current: Pending?
    private var timer: Cancellation?
    private var attempt = UUID()
    private var sendStartedAt: TimeInterval?
    private var bleCompletedAt: TimeInterval?
    private var bleSendMs: Int?
    private var reconnectStarted: Date?
    private var started = false
    private let ackTimeout: TimeInterval
    private let maxRetries: Int

    init(transport: Transport, scheduler: SessionScheduler? = nil,
         logger: EventLogging? = nil, preferences: UserDefaults = .standard,
         ackTimeout: TimeInterval = 2, maxRetries: Int = 2) {
        self.transport = transport
        self.scheduler = scheduler ?? TaskScheduler()
        self.logger = logger ?? EventLogger.shared
        self.preferences = preferences
        self.ackTimeout = ackTimeout; self.maxRetries = maxRetries
        if let saved = preferences.string(forKey: Self.trustedPeerKey),
           let id = UUID(uuidString: saved) {
            self.trustedPeerID = id
            transport.trustedPeerID = id
        } else if let transportTrusted = transport.trustedPeerID {
            self.trustedPeerID = transportTrusted
        }
        transport.onConnectionChange = { [weak self] state in self?.connectionChanged(state) }
        transport.onAck = { [weak self] ack in self?.onAckReceived(ack) }
        transport.onStatus = { [weak self] detail in self?.connectionDetail = detail }
        transport.onPeerVersion = { [weak self] info in self?.receiverVersion = info }
        transport.onStudyState = { [weak self] message in self?.onStudyState?(message) }
        transport.onClipboardText = { [weak self] message in self?.onClipboardText?(message) }
    }

    @discardableResult func pinConnectedPeer() -> Bool {
        guard connectionState == .connected, let peerID = transport.connectedPeerID else { return false }
        trustedPeerID = peerID
        transport.trustedPeerID = peerID
        preferences.set(peerID.uuidString, forKey: Self.trustedPeerKey)
        logger.record(OperationEvent("trusted_peer_pinned"))
        return true
    }

    func revokeTrustedPeer() {
        trustedPeerID = nil
        transport.trustedPeerID = nil
        preferences.removeObject(forKey: Self.trustedPeerKey)
        logger.record(OperationEvent("trusted_peer_revoked"))
    }

    func isPeerAuthorized(_ peerID: UUID) -> Bool {
        trustedPeerID == nil || trustedPeerID == peerID
    }

    func start() { guard !started else { return }; started = true; transport.start() }
    var supportsIndependentStudy: Bool { receiverVersion?.capabilities?.contains("study_independent_v1") == true }
    var supportsStudyRepeat: Bool { receiverVersion?.capabilities?.contains("study_repeat_v1") == true }
    var supportsStudySync: Bool { receiverVersion?.capabilities?.contains("study_sync_v1") == true }
    func textMessage(_ text: String) -> OutgoingMessage {
        guard let context = studyInputContext else { return .text(text) }
        return OutgoingMessage(id: UUID(), type: .studyInput, payload: MessagePayload(text: text,
            syncID: context.syncID, revision: context.revision, taskID: context.taskID))
    }
    var supportsClipboardTransfer: Bool { receiverVersion?.capabilities?.contains("clipboard_transfer") == true }
    var supportsOfficeShortcuts: Bool { receiverVersion?.capabilities?.contains("office_shortcuts") == true }
    var supportsTrackpad: Bool { receiverVersion?.capabilities?.contains("trackpad") == true }
    var primaryModifier: KeyModifier { receiverVersion?.platform == "macOS" ? .command : .ctrl }
    func stop() {
        started = false
        transport.stop()
        connectionState = .disconnected
        receiverVersion = nil
        failQueue()
        if current != nil { finish(.failure(.disconnected)) }
    }

    func enqueue(_ message: OutgoingMessage, completion: @escaping (Result<Void, SendFailure>) -> Void = { _ in }) {
        guard connectionState == .connected else { completion(.failure(.disconnected)); return }
        guard queue.count < 32 else { completion(.failure(.queueFull)); return }
        guard current?.message.id != message.id && !queue.contains(where: { $0.message.id == message.id }) else { return }
        queue.append(Pending(message: message, completion: completion, started: Date(),
                             enqueuedAt: ProcessInfo.processInfo.systemUptime,
                             queueDepth: queue.count + (current == nil ? 0 : 1) + 1,
                             skipsAck: supportsTrackpad && receiverVersion?.capabilities?.contains("trackpad_unacked_v1") == true
                                && message.type == .pointer && ["move", "scroll"].contains(message.payload.action ?? "")))
        processQueue()
    }

    private func processQueue() {
        guard current == nil, connectionState == .connected, !queue.isEmpty else { return }
        current = queue.removeFirst()
        current!.queueWaitMs = Self.elapsedMs(since: current!.enqueuedAt)
        isSending = true; lastError = nil
        log("send_started")
        sendCurrentMessage()
    }

    private func sendCurrentMessage() {
        guard let current, connectionState == .connected else { return }
        timer?.cancel(); transport.cancelPending()
        attempt = UUID(); let token = attempt
        sendStartedAt = ProcessInfo.processInfo.systemUptime
        bleCompletedAt = nil
        bleSendMs = nil
        // A stalled BLE buffer has a separate deadline; ACK timing starts after the last chunk.
        timer = scheduler.schedule(after: 60) { [weak self] in self?.onTimeout() }
        transport.send(current.message) { [weak self] result in
            guard let self, self.attempt == token, self.current?.message.id == current.message.id else { return }
            self.timer?.cancel()
            switch result {
            case .success:
                self.bleSendMs = self.sendStartedAt.map { Self.elapsedMs(since: $0) }
                self.bleCompletedAt = ProcessInfo.processInfo.systemUptime
                if current.skipsAck { self.finish(.success(())); return }
                self.timer = self.scheduler.schedule(after: current.message.type == .studySync ? 30 : self.ackTimeout) { [weak self] in self?.onTimeout() }
            case .failure(let error): self.finish(.failure(error))
            }
        }
    }

    func onAckReceived(_ ack: AckMessage) {
        guard ack.isValid, current?.message.id == ack.id else { return }
        if ack.status == "success" { finish(.success(())) }
        else { finish(.failure(.rejected(ack.error ?? "INPUT_FAILED"))) }
    }

    func onTimeout() {
        guard current != nil else { return }
        if connectionState == .connected && !current!.skipsAck && current!.retryCount < maxRetries {
            current!.retryCount += 1; log("send_retry"); sendCurrentMessage()
        } else {
            if current?.message.type == .command || current?.message.type == .keyCombination {
                failQueuedShortcutsAfterTimeout()
            }
            finish(.failure(.timeout))
        }
    }

    private func finish(_ result: Result<Void, SendFailure>) {
        guard let completed = current else { return }
        timer?.cancel(); timer = nil; attempt = UUID(); transport.cancelPending()
        let success: Bool
        switch result {
        case .success: success = true
        case .failure(let error): success = false; lastError = error.localizedDescription
        }
        log(success ? "send_success" : "send_failed", success: success)
        sendStartedAt = nil; bleCompletedAt = nil; bleSendMs = nil
        current = nil; isSending = false
        completed.completion(result)
        processQueue()
    }

    private func connectionChanged(_ state: ConnectionState) {
        let previous = connectionState
        guard state != previous else { return }
        connectionState = state
        experimentEventHandler?("connection_state", state.rawValue, nil, ["state": state.rawValue])
        if state == .connected {
            if let began = reconnectStarted {
                var event = OperationEvent("reconnect_success")
                event.reconnect_duration_ms = Int(Date().timeIntervalSince(began) * 1000)
                logger.record(event); reconnectStarted = nil
            }
            if current != nil {
                if current!.retryCount < maxRetries {
                    current!.retryCount += 1; log("send_retry"); sendCurrentMessage()
                } else { finish(.failure(.timeout)) }
            } else { processQueue() }
        } else if previous == .connected {
            receiverVersion = nil
            studyInputContext = nil
            reconnectStarted = Date()
            logger.record(OperationEvent("connection_lost"))
            logger.record(OperationEvent("reconnect_started"))
            timer?.cancel(); attempt = UUID(); transport.cancelPending(); failQueue()
            if let pending = current, pending.skipsAck || (pending.message.type == .pointer
                && ["dragStart", "dragEnd"].contains(pending.message.payload.action ?? "")) {
                finish(.failure(.disconnected))
            }
            if current != nil {
                timer = scheduler.schedule(after: 15) { [weak self] in self?.finish(.failure(.disconnected)) }
            }
        }
        var event = OperationEvent("connection_changed"); event.connection_state = state.rawValue
        logger.record(event)
    }

    private func failQueue() {
        let pending = queue; queue.removeAll()
        pending.forEach { $0.completion(.failure(.disconnected)) }
    }
    private func failQueuedShortcutsAfterTimeout() {
        let pending = queue
        queue = pending.filter { $0.message.type != .command && $0.message.type != .keyCombination }
        pending.filter { $0.message.type == .command || $0.message.type == .keyCombination }
            .forEach { $0.completion(.failure(.timeout)) }
    }
    private static func elapsedMs(since start: TimeInterval) -> Int {
        max(0, Int((ProcessInfo.processInfo.systemUptime - start) * 1000))
    }
    private func log(_ type: String, success: Bool? = nil) {
        guard let current, current.message.type != .studySync else { return }
        var event = OperationEvent([.text, .studyInput].contains(current.message.type) ? type.replacingOccurrences(of: "send_", with: "text_send_") : type)
        event.message_id = current.message.id; event.retry_count = current.retryCount
        event.text_length = current.message.payload.text?.count
        event.input_method = [.text, .studyInput].contains(current.message.type) ? "system_keyboard" : "shortcut"
        event.send_success = success
        event.connection_state = connectionState.rawValue
        event.queue_wait_ms = current.queueWaitMs
        event.queue_depth = current.queueDepth
        event.ble_send_ms = bleSendMs
        if success != nil { event.ack_wait_ms = bleCompletedAt.map { Self.elapsedMs(since: $0) } }
        if success != nil { event.send_latency_ms = Int(Date().timeIntervalSince(current.started) * 1000) }
        logger.record(event)
        if type == "send_retry" {
            experimentEventHandler?("retry", current.message.type.rawValue, current.message.id,
                                    ["retry_count": String(current.retryCount)])
        }
    }
}
