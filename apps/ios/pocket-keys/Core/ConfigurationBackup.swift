import Foundation

struct ConfigurationBackup: Codable, Equatable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let exportedAt: Date
    let presets: [ShortcutPreset]
    let selectedPresetID: UUID?
    let templates: [PhraseTemplate]
    let keepsTemplateOrder: Bool
    let largeShortcutButtons: Bool
    let clearTextGestureEnabled: Bool
    let savesHistory: Bool
    let showTrackpadPage: Bool
    let defaultStartPage: Int
    let shortcutVerticalPosition: Double?

    var isValid: Bool {
        guard schemaVersion == Self.currentSchemaVersion,
              !presets.isEmpty, presets.count <= 20,
              presets.allSatisfy(\.isValid),
              Set(presets.map(\.id)).count == presets.count,
              templates.count <= PhraseTemplateStore.maximumCount,
              templates.allSatisfy(\.isValid),
              Set(templates.map(\.id)).count == templates.count,
              (0...3).contains(defaultStartPage),
              shortcutVerticalPosition.map({ $0.isFinite && (0...1).contains($0) }) ?? true else { return false }
        if let selectedPresetID, !presets.contains(where: { $0.id == selectedPresetID }) {
            return false
        }
        return true
    }

    @MainActor static func export(model: KeyboardModel, preferences: UserDefaults = .standard, now: Date = Date()) -> ConfigurationBackup {
        let selectedID = model.shortcuts.presets.indices.contains(model.shortcuts.currentPage)
            ? model.shortcuts.presets[model.shortcuts.currentPage].id
            : model.shortcuts.presets.first?.id
        let startPage = preferences.object(forKey: "defaultStartPage") as? Int ?? 2
        let clampedStart = min(3, max(0, startPage))
        return ConfigurationBackup(
            schemaVersion: currentSchemaVersion,
            exportedAt: now,
            presets: model.shortcuts.presets,
            selectedPresetID: selectedID,
            templates: model.templates.items,
            keepsTemplateOrder: model.templates.keepsOrder,
            largeShortcutButtons: preferences.object(forKey: "largeShortcutButtons") as? Bool ?? false,
            clearTextGestureEnabled: preferences.object(forKey: "clearTextGestureEnabled") as? Bool ?? true,
            savesHistory: model.savesHistory,
            showTrackpadPage: preferences.object(forKey: "showTrackpadPage") as? Bool ?? true,
            defaultStartPage: clampedStart,
            shortcutVerticalPosition: preferences.object(forKey: "shortcutVerticalPosition") as? Double ?? 0
        )
    }

    func encodedJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    static func decode(from data: Data) throws -> ConfigurationBackup {
        let backup = try JSONDecoder().decode(ConfigurationBackup.self, from: data)
        guard backup.isValid else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return backup
    }

    @MainActor @discardableResult func apply(to model: KeyboardModel, preferences: UserDefaults = .standard) -> Bool {
        guard isValid else { return false }
        let oldPresets = model.shortcuts.presets
        let oldSelectedID = oldPresets.indices.contains(model.shortcuts.currentPage) ? oldPresets[model.shortcuts.currentPage].id : nil
        guard model.shortcuts.replaceAll(presets, selectedID: selectedPresetID) else { return false }
        guard model.templates.replaceAll(templates) else {
            _ = model.shortcuts.replaceAll(oldPresets, selectedID: oldSelectedID)
            return false
        }
        model.templates.keepsOrder = keepsTemplateOrder
        model.savesHistory = savesHistory
        preferences.set(largeShortcutButtons, forKey: "largeShortcutButtons")
        preferences.set(clearTextGestureEnabled, forKey: "clearTextGestureEnabled")
        preferences.set(showTrackpadPage, forKey: "showTrackpadPage")
        preferences.set(defaultStartPage, forKey: "defaultStartPage")
        preferences.set(shortcutVerticalPosition ?? 0, forKey: "shortcutVerticalPosition")
        return true
    }
}
