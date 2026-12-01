import Foundation

enum EmptyEditorKeyDetector {
    static func deletionCommand(currentText: String, hasMarkedText: Bool) -> InputCommand? {
        currentText.isEmpty && !hasMarkedText ? .backspace : nil
    }

    static func replacementCommand(currentText: String, replacementText: String,
                                   hasMarkedText: Bool) -> InputCommand? {
        guard currentText.isEmpty, !hasMarkedText, replacementText == "\n" else { return nil }
        return .enter
    }
}
