import Foundation

// Only these metadata fields can be written. Text and shortcut labels are never logged.
struct OperationEvent: Codable {
    let timestamp: Date
    let event_type: String
    var message_id: UUID?
    var preset_id: UUID?
    var shortcut_id: UUID?
    var input_method: String?
    var text_length: Int?
    var connection_state: String?
    var send_latency_ms: Int?
    var queue_wait_ms: Int?
    var ble_send_ms: Int?
    var ack_wait_ms: Int?
    var queue_depth: Int?
    var send_success: Bool?
    var retry_count: Int?
    var reconnect_duration_ms: Int?
    var history_count: Int?
    var template_id: UUID?
    var template_count: Int?

    init(_ type: String) { timestamp = Date(); event_type = type }
}

@MainActor protocol EventLogging { func record(_ event: OperationEvent) }

@MainActor final class EventLogger: EventLogging {
    static let shared = EventLogger()
    private let directory: URL?
    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory,
                                                              in: .userDomainMask).first?
            .appendingPathComponent("VirtualKeyboard", isDirectory: true)
    }
    func record(_ event: OperationEvent) {
        guard let directory else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("events.jsonl")
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 1_048_576 {
                let previous = directory.appendingPathComponent("events.previous.jsonl")
                if FileManager.default.fileExists(atPath: previous.path) { try FileManager.default.removeItem(at: previous) }
                try FileManager.default.moveItem(at: url, to: previous)
            }
            let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
            var data = try encoder.encode(event); data.append(10)
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd(); try handle.write(contentsOf: data)
        } catch { /* Logging failure must not interrupt input. */ }
    }
}
