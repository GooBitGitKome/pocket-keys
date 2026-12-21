import SwiftUI

struct SelectionTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var selectedRange: NSRange
    @Binding var selectionHead: Int
    @Binding var isFocused: Bool
    let isSending: Bool
    let onEmptyKey: (InputCommand) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view = EmptyAwareTextView()
        view.onEmptyDelete = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onEmptyKey(.backspace)
        }
        view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textColor = UIColor(named: "PKText")
        view.tintColor = UIColor(named: "PKAction")
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        view.keyboardDismissMode = .none
        view.text = text
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        view.textColor = UIColor(named: "PKText")
        view.tintColor = UIColor(named: "PKAction")
        if view.text != text && view.markedTextRange == nil { view.text = text }
        let safeStart = min(max(0, selectedRange.location), (view.text as NSString).length)
        let safeLength = min(max(0, selectedRange.length), (view.text as NSString).length - safeStart)
        let safeRange = NSRange(location: safeStart, length: safeLength)
        if selectedRange != safeRange { selectedRange = safeRange }
        if selectionHead > (view.text as NSString).length { selectionHead = (view.text as NSString).length }
        if view.selectedRange != safeRange && view.markedTextRange == nil {
            context.coordinator.isSettingSelection = true
            view.selectedRange = safeRange
            context.coordinator.isSettingSelection = false
        }
        if isFocused && !view.isFirstResponder { view.becomeFirstResponder() }
    }
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: SelectionTextView
        var isSettingSelection = false
        init(_ parent: SelectionTextView) { self.parent = parent }
        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard !parent.isSending else { return false }
            if let command = EmptyEditorKeyDetector.replacementCommand(
                currentText: textView.text, replacementText: text,
                hasMarkedText: textView.markedTextRange != nil) {
                parent.onEmptyKey(command)
                return false
            }
            return true
        }
        func textViewDidChange(_ textView: UITextView) { parent.text = textView.text }
        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isSettingSelection else { return }
            guard textView.markedTextRange == nil else { return }
            let range = textView.selectedRange
            if parent.selectedRange != range {
                parent.selectedRange = range
                parent.selectionHead = NSMaxRange(range)
            }
        }
        func textViewDidBeginEditing(_ textView: UITextView) { parent.isFocused = true }
    }
}

private final class EmptyAwareTextView: UITextView {
    var onEmptyDelete: (() -> Void)?

    override func deleteBackward() {
        if let command = EmptyEditorKeyDetector.deletionCommand(
            currentText: text, hasMarkedText: markedTextRange != nil), command == .backspace {
            onEmptyDelete?()
        } else {
            super.deleteBackward()
        }
    }
}
