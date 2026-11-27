import Foundation
import Combine

enum ShortcutKind: String, Codable, CaseIterable { case empty, command, keyCombination }

struct Shortcut: Codable, Equatable, Identifiable {
    var id = UUID()
    var label = ""
    var kind: ShortcutKind = .empty
    var command: InputCommand = .copy
    var modifiers: [KeyModifier] = []
    var key = ""

    init(command: InputCommand? = nil) {
        if let command { self.command = command; label = command.label; kind = .command }
    }
    var isValid: Bool {
        kind == .empty || (!label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && label.count <= 24 &&
            (kind == .command || (KeyValidation.isValid(key) && Set(modifiers).count == modifiers.count)))
    }
    func message() -> OutgoingMessage? {
        guard isValid else { return nil }
        switch kind {
        case .empty: return nil
        case .command: return .command(command)
        case .keyCombination: return .combination(modifiers, key: key)
        }
    }
}

struct ShortcutPreset: Codable, Equatable, Identifiable {
    static let slotCount = 16
    var id = UUID()
    var name: String
    var slots: [Shortcut]
    init(name: String, commands: [InputCommand] = []) {
        self.name = name
        slots = commands.prefix(Self.slotCount).map { Shortcut(command: $0) }
        slots += (slots.count..<Self.slotCount).map { _ in Shortcut() }
    }
    init(name: String, slots: [Shortcut]) {
        self.name = name
        self.slots = Array(slots.prefix(Self.slotCount))
        self.slots += (self.slots.count..<Self.slotCount).map { _ in Shortcut() }
    }
    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 40 &&
        slots.count == Self.slotCount && slots.allSatisfy(\.isValid) &&
        Set(slots.map(\.id)).count == Self.slotCount
    }
    static var defaults: [Self] {
        [Self(name: "基本操作", slots: [Shortcut(command: .copy), Shortcut(command: .paste), Shortcut(command: .cut), Shortcut(command: .selectAll),
                                       Shortcut(command: .undo), Shortcut(command: .redo), Shortcut(command: .save), Shortcut(command: .find),
                                       Shortcut(command: .tab), key("Shift+Tab", [.shift], "tab"), Shortcut(command: .enter), Shortcut(command: .backspace),
                                       Shortcut(command: .cursorUp), Shortcut(command: .cursorDown), Shortcut(command: .cursorLeft), Shortcut(command: .cursorRight)]),
         Self(name: "文書・Office", commands: [.save, .undo, .redo, .find, .findReplace, .selectAll, .copy, .paste,
                                              .cut, .bold, .italic, .underline, .link, .print, .saveAs, .cellFormat]),
         Self(name: "移動", commands: [.home, .end, .pageUp, .pageDown, .tab, .escape, .backspace, .enter, .cursorLeft, .cursorDown, .cursorUp, .cursorRight, .copy, .paste, .undo, .selectAll])]
    }
    private static func key(_ label: String, _ modifiers: [KeyModifier], _ key: String) -> Shortcut {
        var item = Shortcut()
        item.label = label; item.kind = .keyCombination; item.modifiers = modifiers; item.key = key
        return item
    }
}

@MainActor final class ShortcutStore: ObservableObject {
    @Published private(set) var presets: [ShortcutPreset]
    @Published private(set) var currentPage: Int
    private let defaults: UserDefaults
    private let logger: EventLogging
    private let storageKey = "virtualkeyboard.presets.v2.4"
    private let legacyStorageKey = "virtualkeyboard.presets.v2"
    private struct Saved: Codable { let presets: [ShortcutPreset]; let selectedID: UUID }

    init(defaults: UserDefaults = .standard, logger: EventLogging? = nil) {
        self.defaults = defaults; self.logger = logger ?? EventLogger.shared
        if let saved = Self.decode(defaults.data(forKey: storageKey)), Self.isValid(saved.presets) {
            let refreshed = Self.refreshDefaults(saved.presets)
            presets = refreshed
            currentPage = refreshed.firstIndex(where: { $0.id == saved.selectedID }) ?? 0
        } else if let legacy = Self.decode(defaults.data(forKey: legacyStorageKey)),
                  let migrated = Self.migrate(legacy.presets) {
            presets = migrated
            currentPage = migrated.firstIndex(where: { $0.id == legacy.selectedID }) ?? 0
        } else { presets = ShortcutPreset.defaults; currentPage = 0 }
        persist()
    }
    func selectPage(_ index: Int) {
        guard presets.indices.contains(index), index != currentPage else { return }
        currentPage = index; persist()
        var event = OperationEvent("preset_changed"); event.preset_id = presets[index].id; logger.record(event)
    }
    func save(_ preset: ShortcutPreset) -> Bool {
        guard preset.isValid else { return false }
        if let index = presets.firstIndex(where: { $0.id == preset.id }) {
            presets[index] = preset; currentPage = index
        } else {
            guard presets.count < 20 else { return false }
            presets.append(preset); currentPage = presets.count - 1
        }
        persist(); return true
    }
    @discardableResult func replaceAll(_ newPresets: [ShortcutPreset], selectedID: UUID? = nil) -> Bool {
        guard Self.isValid(newPresets) else { return false }
        presets = newPresets
        currentPage = newPresets.firstIndex(where: { $0.id == selectedID }) ?? 0
        persist()
        logger.record(OperationEvent("presets_restored"))
        return true
    }
    private func persist() {
        guard let data = try? JSONEncoder().encode(Saved(presets: presets, selectedID: presets[currentPage].id)) else { return }
        defaults.set(data, forKey: storageKey)
    }

    private static func decode(_ data: Data?) -> Saved? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(Saved.self, from: data)
    }
    private static func refreshDefaults(_ saved: [ShortcutPreset]) -> [ShortcutPreset] {
        var result = saved
        for index in 0..<min(3, result.count) {
            let old = result[index]
            let expected = ShortcutPreset.defaults[index]
            let isExpectedName = old.name == expected.name || (index == 1 && old.name == "文書編集")
            if isExpectedName {
                let baseline = index == 0 ? previousBasicCommands : (index == 1 ? previousOfficeCommands : previousMoveCommands)
                let untouched = old.slots.allSatisfy({ $0.kind == .empty || $0.kind == .command }) &&
                    old.slots.count == ShortcutPreset.slotCount &&
                    old.slots.prefix(baseline.count).enumerated().allSatisfy { $0.element.kind == .command && $0.element.command == baseline[$0.offset] && $0.element.label == baseline[$0.offset].label } &&
                    old.slots.dropFirst(baseline.count).allSatisfy { $0.kind == .empty }
                if untouched || (index == 0 && matchesPreviousBasicDefault(old)) {
                    var replacement = expected; replacement.id = old.id; result[index] = replacement
                }
            }
        }
        return result
    }
    private static let previousMoveCommands: [InputCommand] = [.home, .end, .pageUp, .pageDown, .tab, .escape, .backspace, .enter, .cursorLeft, .cursorDown, .cursorUp, .cursorRight]
    private static let previousBasicCommands: [InputCommand] = [.copy, .paste, .cut, .selectAll, .undo, .redo, .save, .find, .tab, .enter, .backspace, .delete, .cursorLeft, .cursorDown, .cursorUp, .cursorRight]
    private static let previousOfficeCommands: [InputCommand] = [.cut, .copy, .paste, .redo, .save, .find, .selectAll, .undo, .home, .end, .pageUp, .pageDown]
    private static func matchesPreviousBasicDefault(_ preset: ShortcutPreset) -> Bool {
        let commands: [InputCommand] = [.copy, .paste, .cut, .selectAll, .undo, .redo, .save, .find,
                                        .cursorUp, .cursorDown, .cursorLeft, .cursorRight, .tab]
        var shiftTab = Shortcut()
        shiftTab.label = "Shift+Tab"; shiftTab.kind = .keyCombination
        shiftTab.modifiers = [.shift]; shiftTab.key = "tab"
        let expected = commands.map { Shortcut(command: $0) } + [
            shiftTab, Shortcut(command: .enter), Shortcut(command: .backspace)
        ]
        return preset.slots.count == ShortcutPreset.slotCount && zip(preset.slots, expected).allSatisfy { actual, baseline in
            actual.kind == baseline.kind && actual.command == baseline.command && actual.label == baseline.label &&
                actual.modifiers == baseline.modifiers && actual.key == baseline.key
        }
    }
    private static func isValid(_ presets: [ShortcutPreset]) -> Bool {
        !presets.isEmpty && presets.count <= 20 && presets.allSatisfy(\.isValid) &&
        Set(presets.map(\.id)).count == presets.count
    }
    private static func migrate(_ legacy: [ShortcutPreset]) -> [ShortcutPreset]? {
        guard !legacy.isEmpty, legacy.count <= 20,
              Set(legacy.map(\.id)).count == legacy.count,
              legacy.allSatisfy({ preset in
                  !preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  preset.name.count <= 40 && preset.slots.count == 12 &&
                  preset.slots.allSatisfy(\.isValid) && Set(preset.slots.map(\.id)).count == 12
              }) else { return nil }
        let migrated = legacy.enumerated().map { index, old in
            var migrated = old
            if index == 0 && matchesLegacyBasic(old) {
                let replacement = ShortcutPreset.defaults[0]
                migrated.slots = replacement.slots
            } else {
                migrated.slots += (migrated.slots.count..<ShortcutPreset.slotCount).map { _ in Shortcut() }
            }
            return migrated
        }
        return refreshDefaults(migrated)
    }
    private static func matchesLegacyBasic(_ preset: ShortcutPreset) -> Bool {
        let commands: [InputCommand] = [.copy, .paste, .undo, .selectAll, .tab, .delete,
                                        .backspace, .enter, .cursorLeft, .cursorDown, .cursorUp, .cursorRight]
        guard preset.name == "基本操作", preset.slots.count == commands.count else { return false }
        return zip(preset.slots, commands).allSatisfy { pair in
            pair.0.kind == .command && pair.0.command == pair.1 && pair.0.label == pair.1.label
        }
    }
}
