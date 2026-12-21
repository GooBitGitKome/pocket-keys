import SwiftUI

struct ShortcutPageView: View {
    let preset: ShortcutPreset
    @ObservedObject var model: KeyboardModel
    @Binding var adjustingShortcuts: Bool
    @Binding var shortcutVerticalPosition: Double
    @Binding var latchedModifiers: Set<KeyModifier>
    let largeShortcutButtons: Bool
    @Environment(\.sizeCategory) private var sizeCategory

    private var usesLargeShortcutLayout: Bool {
        largeShortcutButtons || sizeCategory.isAccessibilityCategory
    }
    private var shortcutColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 8), count: usesLargeShortcutLayout ? 2 : 4)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(preset.name).font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button(adjustingShortcuts ? "完了" : "位置調整") { adjustingShortcuts.toggle() }
                            .buttonStyle(PocketButtonStyle(padding: 4))
                    }
                    if adjustingShortcuts {
                        HStack {
                            Button { shortcutVerticalPosition = max(0, shortcutVerticalPosition - 0.1) } label: {
                                Label("上へ", systemImage: "arrow.up")
                            }
                            Button { shortcutVerticalPosition = min(1, shortcutVerticalPosition + 0.1) } label: {
                                Label("下へ", systemImage: "arrow.down")
                            }
                            Button("標準位置") { shortcutVerticalPosition = 0 }
                        }.buttonStyle(PocketButtonStyle(padding: 4))
                    }
                    if showsOfficeNotice(for: preset) {
                        Text("このページにはPC受信アプリ2.5.0以降が必要です")
                            .font(.caption).foregroundColor(PocketAppearance.secondary)
                    }
                    if model.session.connectionState != .connected {
                        Text("PCに接続するとショートカットを操作できます。")
                            .font(.caption).foregroundColor(PocketAppearance.secondary)
                    }
                    if model.pendingShortcutCount > 0 {
                        Text("PCの操作結果を待っています（\(model.pendingShortcutCount)件）")
                            .font(.caption).foregroundColor(PocketAppearance.secondary)
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                    let noticeHeight: CGFloat = (showsOfficeNotice(for: preset) ? 28 : 0) + (model.session.connectionState != .connected ? 28 : 0) + (model.pendingShortcutCount > 0 ? 28 : 0) + (adjustingShortcuts ? 54 : 0)
                    let cellHeight = shortcutCellHeight(availableHeight: geometry.size.height - noticeHeight, hasNotice: false)
                    let rows = usesLargeShortcutLayout ? 8 : 4
                    let gridHeight = CGFloat(rows) * cellHeight + CGFloat(rows - 1) * 8
                    let reserved: CGFloat = 48 + 40 + 12 + 52 + 32 + noticeHeight
                    let spare = max(0, geometry.size.height - reserved - gridHeight)
                    Color.clear.frame(height: spare * min(1, max(0, shortcutVerticalPosition)))
                    shortcutGrid(preset, cellHeight: cellHeight)
                    Spacer(minLength: 12)
                    modifierToggles
                }.padding(16)
                .frame(minHeight: geometry.size.height, alignment: .top)
            }
        }
    }

    private func showsOfficeNotice(for preset: ShortcutPreset) -> Bool {
        preset.name == "文書・Office" && model.session.connectionState == .connected && !model.session.supportsOfficeShortcuts
    }

    private func shortcutCellHeight(availableHeight: CGFloat, hasNotice: Bool) -> CGFloat {
        // Reserve the title, three VStack gaps, minimum spacer, toggles, grid row gaps,
        // outer padding, and the optional Office notice before sizing the four rows.
        let reservedHeight: CGFloat = 22 + 30 + 12 + 42 + 24 + 32 + (hasNotice ? 28 : 0)
        return (usesLargeShortcutLayout ? 80 : max(44, (availableHeight - reservedHeight) / 4)) / 2
    }

    private var modifierToggles: some View {
        Group {
            if sizeCategory.isAccessibilityCategory {
                VStack(alignment: .leading, spacing: 8) {
                    modifierToggle(.ctrl, label: "Ctrl")
                    modifierToggle(.alt, label: "Alt")
                    modifierToggle(.shift, label: "Shift")
                }
            } else {
                HStack(spacing: 8) {
                    modifierToggle(.ctrl, label: "Ctrl")
                    modifierToggle(.alt, label: "Alt")
                    Spacer(minLength: 4)
                    modifierToggle(.shift, label: "Shift")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityHint("オンにした修飾キーはカーソル操作とキーの組み合わせに適用されます。ページ切替または切断で解除されます")
    }

    private func modifierToggle(_ modifier: KeyModifier, label: String) -> some View {
        let isOn = latchedModifiers.contains(modifier)
        return Button {
            if isOn { latchedModifiers.remove(modifier) }
            else { latchedModifiers.insert(modifier) }
        } label: {
            HStack(spacing: 4) {
                if isOn { Image(systemName: "checkmark").accessibilityHidden(true) }
                Text(label)
            }.font(.subheadline.bold()).frame(minWidth: 58, minHeight: 44)
        }
        .buttonStyle(PocketButtonStyle(selected: isOn, padding: 4))
        .accessibilityLabel("\(label)トグル")
        .accessibilityValue(isOn ? "オン" : "オフ")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func shortcutGrid(_ preset: ShortcutPreset, cellHeight: CGFloat) -> some View {
            LazyVGrid(columns: shortcutColumns, spacing: 8) {
                ForEach(preset.slots) { shortcut in
                    // 呼び出し側はそのまま
                    shortcutCell(for: shortcut, presetID: preset.id, cellHeight: cellHeight)
                }
            }
        }

        // 変更点： presetID: String を presetID: UUID に変更
        private func shortcutCell(for shortcut: Shortcut, presetID: UUID, cellHeight: CGFloat) -> some View {
            let isEmpty = shortcut.kind == .empty

            return Button {
                model.press(shortcut, presetID: presetID,
                            additionalModifiers: KeyModifier.allCases.filter { latchedModifiers.contains($0) })
            } label: {
                Text(isEmpty ? "—" : shortcut.label)
                    .font(usesLargeShortcutLayout ? .title3.weight(.semibold) : .subheadline.weight(.semibold))
                    .lineLimit(sizeCategory.isAccessibilityCategory ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: cellHeight)
            }
            .buttonStyle(PocketButtonStyle(padding: 0))
            .disabled(isShortcutDisabled(shortcut))
            .accessibilityLabel(isEmpty ? "未設定" : shortcut.label)
        }

    private func isShortcutDisabled(_ shortcut: Shortcut) -> Bool {
        if model.session.studyInputContext != nil || shortcut.kind == .empty || model.session.connectionState != .connected || model.isTextSending || model.experimentInputBlocked { return true }
        if shortcut.command == .copy && model.isClipboardRequestPending { return true }
        let officeCommands: [InputCommand] = [.findReplace, .bold, .italic, .underline, .link, .print, .saveAs, .cellFormat]
        return shortcut.kind == .command && officeCommands.contains(shortcut.command) && !model.session.supportsOfficeShortcuts
    }
}
