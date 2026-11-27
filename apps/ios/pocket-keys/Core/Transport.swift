import Foundation

enum ConnectionState: String { case disconnected, connecting, connected, reconnecting }

enum SendFailure: Error, Equatable, LocalizedError {
    case disconnected, timeout, transport, queueFull, tooLarge, rejected(String)
    var errorDescription: String? {
        switch self {
        case .disconnected: return "PCとの接続を確認してください。文章は保持しています。"
        case .timeout: return "送信結果を確認できませんでした。PCを確認してから再試行してください。"
        case .transport: return "通信に失敗しました。文章は保持しています。"
        case .queueFull: return "処理中です。少し待ってから操作してください。"
        case .tooLarge: return "文章が長すぎます。分けて送信してください。"
        case .rejected: return "PCで入力できませんでした。受信側の権限・設定を確認してください。"
        }
    }
}

@MainActor protocol Transport: AnyObject {
    var onConnectionChange: ((ConnectionState) -> Void)? { get set }
    var onAck: ((AckMessage) -> Void)? { get set }
    var onStatus: ((String?) -> Void)? { get set }
    var onPeerVersion: ((PeerVersionInfo?) -> Void)? { get set }
    var onStudyState: ((StudyStateMessage) -> Void)? { get set }
    var onClipboardText: ((ClipboardTextMessage) -> Void)? { get set }
    var connectedPeerID: UUID? { get }
    var trustedPeerID: UUID? { get set }
    func start()
    func stop()
    func send(_ message: OutgoingMessage, completion: @escaping (Result<Void, SendFailure>) -> Void)
    func cancelPending()
}

extension Transport {
    var connectedPeerID: UUID? { nil }
    var trustedPeerID: UUID? {
        get { nil }
        set {}
    }
}

@MainActor protocol Cancellation { func cancel() }
@MainActor protocol SessionScheduler {
    func schedule(after seconds: TimeInterval, action: @escaping () -> Void) -> Cancellation
}

@MainActor final class TaskScheduler: SessionScheduler {
    final class Token: Cancellation {
        var task: Task<Void, Never>?
        func cancel() { task?.cancel() }
    }
    func schedule(after seconds: TimeInterval, action: @escaping () -> Void) -> Cancellation {
        let token = Token()
        token.task = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            catch { return }
            guard !Task.isCancelled else { return }
            action()
        }
        return token
    }
}
