import Combine
import Foundation

struct SentTextHistoryItem: Codable, Equatable, Identifiable {
    let id: UUID
    let text: String
    let sentAt: Date
}

@MainActor final class SentTextHistoryStore: ObservableObject {
    @Published private(set) var items: [SentTextHistoryItem] = []
    static let maximumCount = 100

    private let fileURL: URL?
    private let logger: EventLogging
    private let fileManager: FileManager

    init(fileURL: URL? = nil, logger: EventLogging? = nil, fileManager: FileManager = .default) {
        self.logger = logger ?? EventLogger.shared
        self.fileManager = fileManager
        self.fileURL = fileURL ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("VirtualKeyboard", isDirectory: true)
            .appendingPathComponent("sent-text-history.json")
        load()
    }

    @discardableResult func append(id: UUID, text: String, sentAt: Date = Date()) -> Bool {
        guard !items.contains(where: { $0.id == id }) else { return true }
        let previous = items
        items.insert(SentTextHistoryItem(id: id, text: text, sentAt: sentAt), at: 0)
        if items.count > Self.maximumCount { items.removeLast(items.count - Self.maximumCount) }
        guard save() else { items = previous; return false }
        record("history_item_added")
        return true
    }

    @discardableResult func delete(id: UUID) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return true }
        let previous = items
        items.remove(at: index)
        guard save() else { items = previous; return false }
        record("history_item_deleted")
        return true
    }

    @discardableResult func removeAll() -> Bool {
        let previous = items
        items.removeAll()
        guard save() else { items = previous; return false }
        record("history_cleared")
        return true
    }

    private func load() {
        guard let fileURL, fileManager.fileExists(atPath: fileURL.path) else { return }
        do {
            let decoded = try JSONDecoder().decode([SentTextHistoryItem].self, from: Data(contentsOf: fileURL))
            var seen = Set<UUID>()
            items = decoded.filter { seen.insert($0.id).inserted }.prefix(Self.maximumCount).map { $0 }
        } catch {
            quarantineCorruptFile(fileURL)
            items = []
            record("history_read_failed")
        }
    }

    private func save() -> Bool {
        guard let fileURL else { record("history_save_failed"); return false }
        do {
            try fileManager.createDirectory(at: fileURL.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(items)
            #if os(iOS)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: fileURL, options: .atomic)
            #endif
            return true
        } catch {
            record("history_save_failed")
            return false
        }
    }

    private func quarantineCorruptFile(_ url: URL) {
        let quarantine = url.deletingPathExtension().appendingPathExtension("corrupt")
        try? fileManager.removeItem(at: quarantine)
        try? fileManager.moveItem(at: url, to: quarantine)
    }

    private func record(_ type: String) {
        var event = OperationEvent(type)
        event.history_count = items.count
        logger.record(event)
    }
}

// Draft text is private user data, separate from metadata diagnostics.
@MainActor final class DraftStore {
    private let url: URL
    init(fileURL: URL? = nil) {
        url = fileURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VirtualKeyboard/draft.json")
    }
    func load() -> String {
        guard let data = try? Data(contentsOf: url) else { return "" }
        return (try? JSONDecoder().decode(String.self, from: data)) ?? ""
    }
    @discardableResult func save(_ text: String) -> Bool {
        do {
            if text.isEmpty {
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            } else {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try JSONEncoder().encode(text)
                #if os(iOS)
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                #else
                try data.write(to: url, options: .atomic)
                #endif
            }
            return true
        } catch { return false }
    }
}
