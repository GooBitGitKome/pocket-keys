import Combine
import Foundation

struct PhraseTemplate: Codable, Equatable, Identifiable {
    let id: UUID
    var title: String
    var text: String
    let createdAt: Date
    var lastUsedAt: Date?

    init(id: UUID = UUID(), title: String, text: String, createdAt: Date = Date(), lastUsedAt: Date? = nil) {
        self.id = id
        self.title = title
        self.text = text
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
    }

    var isValid: Bool {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return !cleanTitle.isEmpty && cleanTitle.count <= 24 && !text.isEmpty && text.count <= 10_000 &&
        !text.contains("\0")
    }
}

@MainActor final class PhraseTemplateStore: ObservableObject {
    @Published private(set) var items: [PhraseTemplate] = []
    static let maximumCount = 100

    private let preferences: UserDefaults
    var keepsOrder: Bool {
        get { preferences.bool(forKey: "fixedTemplateOrder") }
        set { preferences.set(newValue, forKey: "fixedTemplateOrder"); objectWillChange.send() }
    }
    private let fileURL: URL?
    private let logger: EventLogging
    private let fileManager: FileManager

    init(fileURL: URL? = nil, logger: EventLogging? = nil, fileManager: FileManager = .default,
         preferences: UserDefaults = .standard) {
        self.preferences = preferences
        self.logger = logger ?? EventLogger.shared
        self.fileManager = fileManager
        self.fileURL = fileURL ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("VirtualKeyboard", isDirectory: true)
            .appendingPathComponent("phrase-templates.json")
        load()
    }

    @discardableResult func add(title: String, text: String, now: Date = Date()) -> Bool {
        guard items.count < Self.maximumCount else { return false }
        let item = PhraseTemplate(title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                  text: text, createdAt: now)
        guard item.isValid else { return false }
        let previous = items
        items.insert(item, at: 0)
        guard save() else { items = previous; return false }
        record("template_added", id: item.id)
        return true
    }

    @discardableResult func update(_ item: PhraseTemplate) -> Bool {
        guard item.isValid, let index = items.firstIndex(where: { $0.id == item.id }) else { return false }
        let previous = items
        items[index] = item
        guard save() else { items = previous; return false }
        record("template_updated", id: item.id)
        return true
    }

    @discardableResult func markUsed(id: UUID, at date: Date = Date()) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        let previous = items
        var item = items.remove(at: index)
        item.lastUsedAt = date
        items.insert(item, at: keepsOrder ? index : 0)
        guard save() else { items = previous; return false }
        record("template_selected", id: id, textLength: item.text.count)
        return true
    }

    @discardableResult func delete(id: UUID) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return true }
        let previous = items
        items.remove(at: index)
        guard save() else { items = previous; return false }
        record("template_deleted", id: id)
        return true
    }

    @discardableResult func removeAll() -> Bool {
        let previous = items
        items.removeAll()
        guard save() else { items = previous; return false }
        record("templates_cleared")
        return true
    }

    @discardableResult func replaceAll(_ newItems: [PhraseTemplate]) -> Bool {
        var seen = Set<UUID>()
        guard newItems.count <= Self.maximumCount,
              newItems.allSatisfy(\.isValid),
              newItems.allSatisfy({ seen.insert($0.id).inserted }) else { return false }
        let previous = items
        items = newItems
        guard save() else { items = previous; return false }
        record("templates_restored")
        return true
    }

    private func load() {
        guard let fileURL else { items = Self.defaults; return }
        guard fileManager.fileExists(atPath: fileURL.path) else {
            items = Self.defaults
            _ = save()
            return
        }
        do {
            let decoded = try JSONDecoder().decode([PhraseTemplate].self, from: Data(contentsOf: fileURL))
            var seen = Set<UUID>()
            guard decoded.count <= Self.maximumCount,
                  decoded.allSatisfy(\.isValid),
                  decoded.allSatisfy({ seen.insert($0.id).inserted }) else { throw CocoaError(.fileReadCorruptFile) }
            items = decoded
        } catch {
            quarantineCorruptFile(fileURL)
            items = Self.defaults
            _ = save()
            record("templates_read_failed")
        }
    }

    private func save() -> Bool {
        guard let fileURL else { record("templates_save_failed"); return false }
        do {
            try fileManager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(items)
            #if os(iOS)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: fileURL, options: .atomic)
            #endif
            return true
        } catch {
            record("templates_save_failed")
            return false
        }
    }

    private func quarantineCorruptFile(_ url: URL) {
        let quarantine = url.deletingPathExtension().appendingPathExtension("corrupt")
        try? fileManager.removeItem(at: quarantine)
        try? fileManager.moveItem(at: url, to: quarantine)
    }

    private func record(_ type: String, id: UUID? = nil, textLength: Int? = nil) {
        var event = OperationEvent(type)
        event.template_id = id
        event.template_count = items.count
        event.text_length = textLength
        logger.record(event)
    }

    static var defaults: [PhraseTemplate] {
        let values = [
            ("おはようございます", "おはようございます。"),
            ("こんにちは", "こんにちは。"),
            ("こんばんは", "こんばんは。"),
            ("お世話になります", "お世話になっております。"),
            ("ありがとうございます", "ありがとうございます。"),
            ("よろしくお願いします", "よろしくお願いいたします。"),
            ("承知しました", "承知しました。"),
            ("確認します", "確認いたします。"),
            ("少々お待ちください", "少々お待ちください。"),
            ("失礼いたします", "失礼いたします。"),
        ]
        let base = Date(timeIntervalSince1970: 0)
        return values.enumerated().map { index, value in
            PhraseTemplate(title: value.0, text: value.1,
                           createdAt: base.addingTimeInterval(TimeInterval(index)))
        }
    }
}
