import Foundation

enum InputCommand: String, Codable, CaseIterable, Identifiable {
    case copy, paste, undo, selectAll, cut, redo, save, find
    case findReplace, bold, italic, underline, link, print, saveAs, cellFormat
    case tab, delete, backspace, enter, cursorLeft, cursorDown, cursorUp, cursorRight
    case escape, home, end, pageUp, pageDown
    var id: String { rawValue }
    var label: String {
        switch self {
        case .selectAll: return "Select All"
        case .findReplace: return "検索・置換"
        case .bold: return "太字"
        case .italic: return "斜体"
        case .underline: return "下線"
        case .link: return "リンク"
        case .print: return "印刷"
        case .saveAs: return "別名保存"
        case .cellFormat: return "セル書式"
        case .cursorLeft: return "←"
        case .cursorDown: return "↓"
        case .cursorUp: return "↑"
        case .cursorRight: return "→"
        case .backspace: return "BS"
        case .pageUp: return "Page Up"
        case .pageDown: return "Page Down"
        default: return rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }
}

enum KeyModifier: String, Codable, CaseIterable, Identifiable {
    case command, ctrl, option, alt, shift, primary
    var id: String { rawValue }
    var label: String {
        switch self {
        case .command: return "Command"
        case .ctrl: return "Ctrl"
        case .option: return "Option"
        case .alt: return "Alt"
        case .shift: return "Shift"
        case .primary: return "Ctrl/Command"
        }
    }
}

enum MessageType: String, Codable { case text, command, keyCombination, clipboardRequest, pointer, studySync, studyInput }

struct MessagePayload: Codable, Equatable {
    var text: String?
    var command: InputCommand?
    var modifiers: [KeyModifier]?
    var key: String?
    var action: String?
    var x: Int?
    var y: Int?
    var button: String?
    var syncID: UUID?
    var revision: Int?
    var participantID: String?
    var sessionID: String?
    var method: String?
    var taskID: String?
    var configurationVersion: String?
    var attemptNumber: Int?
    var catalogSignature: String?
    var completedSessions: [IndependentCompletion]?
    enum CodingKeys: String, CodingKey {
        case text, command, modifiers, key, action, x, y, button
        case syncID = "sync_id", revision, participantID = "participant_id", sessionID = "session_id", method
        case taskID = "task_id", configurationVersion = "configuration_version"
        case catalogSignature = "catalog_signature", attemptNumber = "attempt_number"
        case completedSessions = "completed_sessions"
    }
}

struct OutgoingMessage: Codable, Equatable, Identifiable {
    let id: UUID
    let type: MessageType
    let payload: MessagePayload

    static func text(_ text: String, id: UUID = UUID()) -> Self {
        Self(id: id, type: .text, payload: MessagePayload(text: text))
    }
    static func command(_ command: InputCommand) -> Self {
        Self(id: UUID(), type: .command, payload: MessagePayload(command: command))
    }
    static func combination(_ modifiers: [KeyModifier], key: String) -> Self {
        Self(id: UUID(), type: .keyCombination,
             payload: MessagePayload(modifiers: modifiers, key: key))
    }
    static func clipboardRequest() -> Self {
        Self(id: UUID(), type: .clipboardRequest, payload: MessagePayload())
    }
    static func pointerMove(_ x: Int, _ y: Int) -> Self {
        Self(id: UUID(), type: .pointer, payload: MessagePayload(action: "move", x: x, y: y))
    }
    static func pointerScroll(_ x: Int, _ y: Int) -> Self {
        Self(id: UUID(), type: .pointer, payload: MessagePayload(action: "scroll", x: x, y: y))
    }
    static func pointerClick(_ button: String) -> Self {
        Self(id: UUID(), type: .pointer, payload: MessagePayload(action: "click", button: button))
    }
}

struct AckMessage: Codable {
    let id: UUID
    let type: String
    let status: String
    let error: String?
    var isValid: Bool { type == "ack" && ["success", "error"].contains(status) }
}

struct ClipboardTextMessage: Codable {
    let id: UUID
    let type: String
    let payload: Payload
    struct Payload: Codable { let text: String }
    var isValid: Bool { type == "clipboardText" && !payload.text.isEmpty && !payload.text.contains("\0") }
}

enum KeyValidation {
    static let namedKeys = ["tab", "delete", "backspace", "enter", "space", "escape",
                            "left", "down", "up", "right", "home", "end", "pageUp", "pageDown"]
        + (1...12).map { "f\($0)" }
    static func isValid(_ key: String) -> Bool {
        namedKeys.contains(key) || (key.unicodeScalars.count == 1 &&
            key.unicodeScalars.allSatisfy { $0.value >= 33 && $0.value <= 126 })
    }
    static func normalized(_ key: String) -> String {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = Dictionary(uniqueKeysWithValues: namedKeys.map { ($0.lowercased(), $0) })
        if let named = names[value.lowercased()] { return named }
        return value.count == 1 ? value.lowercased() : value
    }
}
