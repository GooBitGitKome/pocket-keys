import SwiftUI

struct InputPageView: View {
    @ObservedObject var model: KeyboardModel
    @Binding var selectedRange: NSRange
    @Binding var selectionHead: Int
    @Binding var selectionAnchor: Int
    @Binding var shiftSelection: Bool
    @Binding var showClearUndo: Bool
    @Binding var inputFocused: Bool
    @AccessibilityFocusState<Bool>.Binding var editorAccessibilityFocused: Bool
    let clearTextGestureEnabled: Bool

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("テキスト入力・確認").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text("\(model.text.count)文字").font(.caption).foregroundColor(PocketAppearance.secondary)
                }
                HStack(alignment: .top, spacing: 8) {
                    editorView(availableHeight: max(120, geometry.size.height - 82))
                    VStack(spacing: 8) {
                        Button { toggleShiftSelection() } label: {
                            VStack(spacing: 1) {
                                Text("SHIFT").font(.caption.bold())
                                if shiftSelection { Image(systemName: "checkmark").font(.caption2).accessibilityHidden(true) }
                            }.frame(width: 48, height: 44)
                        }
                        .buttonStyle(PocketButtonStyle(selected: shiftSelection, padding: 0))
                        .accessibilityLabel("範囲選択").accessibilityValue(shiftSelection ? "オン" : "オフ")
                        .accessibilityAddTraits(shiftSelection ? .isSelected : [])
                        Button { moveCursor(-1) } label: { Image(systemName: "chevron.left").frame(width: 48, height: 44) }
                            .buttonStyle(PocketButtonStyle(padding: 0)).accessibilityLabel("左へ移動")
                        Button { moveCursor(1) } label: { Image(systemName: "chevron.right").frame(width: 48, height: 44) }
                            .buttonStyle(PocketButtonStyle(padding: 0)).accessibilityLabel("右へ移動")
                    }
                }
                if showClearUndo {
                    HStack {
                        Text("文章を消去しました")
                        Spacer()
                        Button("元に戻す") { model.undoText(); showClearUndo = false }
                    }.font(.subheadline).padding(10).background(PocketAppearance.surface).cornerRadius(10)
                }
                }.padding(16)
                .frame(minHeight: geometry.size.height, alignment: .top)
            }
        }
        .accessibilityHint("右へスワイプするとテンプレートページへ移動します")
    }

    private func editorView(availableHeight: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            SelectionTextView(text: $model.text, selectedRange: $selectedRange, selectionHead: $selectionHead,
                              isFocused: Binding(get: { inputFocused }, set: { inputFocused = $0 }),
                              isSending: model.isTextSending,
                              onEmptyKey: { model.sendEmptyEditorKey($0) })
                .frame(height: max(120, availableHeight)).padding(4).disabled(model.experimentInputBlocked)
                .accessibilityLabel("PCへ送信する文章").accessibilityFocused($editorAccessibilityFocused)
            if model.text.isEmpty {
                Text("ここに文章を入力してください\n音声入力も標準キーボードから使えます")
                    .foregroundColor(PocketAppearance.secondary).font(.body)
                    .padding(18).allowsHitTesting(false)
            }
        }
        .background(PocketAppearance.control).cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(PocketAppearance.border))
        .overlay(RoundedRectangle(cornerRadius: 15)
            .stroke(inputFocused ? PocketAppearance.focus : .clear, lineWidth: 3).padding(-4))
        .simultaneousGesture(DragGesture(minimumDistance: 45).onEnded { value in
            guard clearTextGestureEnabled, value.startLocation.y < 28, value.translation.height > 130, abs(value.translation.width) < 60,
                  selectedRange.location == 0, selectedRange.length == 0,
                  !model.text.isEmpty, !model.isTextSending else { return }
            model.clearText(); selectedRange = NSRange(location: 0, length: 0); showClearUndo = true
        })
    }

    private func moveCursor(_ offset: Int) {
        let string = model.text as NSString
        let length = string.length
        if !shiftSelection && selectedRange.length > 0 {
            selectedRange = NSRange(location: offset < 0 ? selectedRange.location : NSMaxRange(selectedRange), length: 0)
            selectionHead = selectedRange.location
            selectionAnchor = selectionHead
            inputFocused = true
            return
        }
        let current = selectionHead
        var destination = min(length, max(0, current))
        if offset < 0, destination > 0 { destination = string.rangeOfComposedCharacterSequence(at: destination - 1).location }
        if offset > 0, destination < length { destination = NSMaxRange(string.rangeOfComposedCharacterSequence(at: destination)) }
        if shiftSelection {
            if selectedRange.length == 0 { selectionAnchor = current }
            let start = min(selectionAnchor, destination)
            selectedRange = NSRange(location: start, length: abs(destination - selectionAnchor))
            selectionHead = destination
        } else {
            selectedRange = NSRange(location: destination, length: 0); selectionAnchor = destination; selectionHead = destination
        }
        inputFocused = true
    }

    private func toggleShiftSelection() {
        if shiftSelection {
            shiftSelection = false
            selectedRange = NSRange(location: selectionHead, length: 0)
            selectionAnchor = selectionHead
        } else {
            shiftSelection = true
            selectionAnchor = selectionHead
        }
        inputFocused = true
    }
}
