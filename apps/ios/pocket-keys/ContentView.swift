import SwiftUI

@MainActor struct ContentView: View {
    @StateObject private var model: KeyboardModel
    @StateObject private var pairing: PairingController
    @State private var showSettings = false
    @State private var showPagePicker = false
    @State private var scrollMode = false
    @State private var adjustingShortcuts = false
    @State private var hasConfiguredInitialView = false
    @State private var selectedPage = 2
    @State private var latchedModifiers: Set<KeyModifier> = []
    @AppStorage("trackpadSensitivity") private var trackpadSensitivity = 1.5
    @State private var reachOffset: CGFloat = 0
    @State private var reachDragOrigin: CGFloat?
    @State private var selectedRange = NSRange(location: 0, length: 0)
    @State private var shiftSelection = false
    @State private var selectionAnchor = 0
    @State private var selectionHead = 0
    @State private var showClearUndo = false
    @State private var showRestoredDraftNotice = false
    @State private var hasShownRestoredDraftNotice = false
    @State private var showSendSuccessNotice = false
    @State private var sendSuccessNoticeID = UUID()
    // SelectionTextView owns the UIKit first responder; keep this as plain state.
    // SwiftUI FocusState has no .focused view to bind to for UIViewRepresentable and
    // can therefore be reset during the text update that follows the first keystroke.
    @State private var inputFocused = false
    @AccessibilityFocusState private var editorAccessibilityFocused: Bool
    @Environment(\.sizeCategory) private var sizeCategory
    @AppStorage("largeShortcutButtons") private var largeShortcutButtons = false
    @AppStorage("shortcutVerticalPosition") private var shortcutVerticalPosition = 0.0
    @AppStorage("clearTextGestureEnabled") private var clearTextGestureEnabled = true
    @AppStorage("showTrackpadPage") private var showTrackpadPage = true
    @AppStorage("defaultStartPage") private var defaultStartPage = 2
    private var usesLargeShortcutLayout: Bool {
        largeShortcutButtons || sizeCategory.isAccessibilityCategory
    }
    private var shortcutColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 8), count: usesLargeShortcutLayout ? 2 : 4)
    }
    private var templateColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 10), count: sizeCategory.isAccessibilityCategory ? 1 : 2)
    }

    init() {
        let transport = BLETransport()
        _model = StateObject(wrappedValue: KeyboardModel(session: SessionManager(transport: transport), draftStore: DraftStore()))
        _pairing = StateObject(wrappedValue: transport.pairing)
    }

    private var initialStartPage: Int {
        let maxPage = model.shortcuts.presets.count + 2
        let candidate = min(maxPage, max(0, defaultStartPage))
        return (!showTrackpadPage && candidate == 0) ? 2 : candidate
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                header
                if selectedPage == 0 {
                    trackpadPage
                } else {
                    TabView(selection: $selectedPage) {
                        templatePage.tag(1)
                        inputPage.tag(2)
                        ForEach(Array(model.shortcuts.presets.enumerated()), id: \.element.id) { index, preset in
                            shortcutPage(preset).tag(index + 3)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                }

                if let notice = model.notice, !notice.hasPrefix("下書きを復元しました"),
                   !notice.hasPrefix("PCへ送信しました") {
                    Text(notice).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.bottom, 6)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
            .overlay(alignment: .top) {
                if showRestoredDraftNotice, let notice = model.notice,
                   notice.hasPrefix("下書きを復元しました") {
                    Text(notice)
                        .font(.subheadline)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundColor(PocketAppearance.onSelection)
                        .background(PocketAppearance.selection, in: RoundedRectangle(cornerRadius: 12))
                        .shadow(radius: 4)
                        .padding(.horizontal, 16).padding(.top, 56)
                        .allowsHitTesting(false)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
            .overlay(alignment: .top) {
                if showSendSuccessNotice, let notice = model.notice,
                   notice.hasPrefix("PCへ送信しました") {
                    Text(notice)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundColor(PocketAppearance.onSelection)
                        .background(PocketAppearance.selection, in: RoundedRectangle(cornerRadius: 12))
                        .shadow(radius: 4)
                        .padding(.horizontal, 16).padding(.top, 56)
                        .allowsHitTesting(false)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
            .offset(y: min(reachOffset, geometry.size.height / 3))
            .background(PocketAppearance.canvas)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if selectedPage != 0 { pageControls(maxOffset: geometry.size.height / 3) }
                    if selectedPage == 2 { sendControls }
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            PresetSettingsView(model: model, pairing: pairing) { showTextPage() }
        }
        // Dismissal is driven by the transport; the sheet's own buttons submit or cancel.
        .sheet(item: Binding(get: { pairing.pinRequest }, set: { _ in })) { request in
            PairingPINSheet(pairing: pairing, request: request)
        }
        .fullScreenCover(isPresented: $showPagePicker) {
            pagePicker
        }
        .onAppear {
            model.session.start()
            if !hasShownRestoredDraftNotice && model.notice?.hasPrefix("下書きを復元しました") == true {
                hasShownRestoredDraftNotice = true
                showRestoredDraftNotice = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    showRestoredDraftNotice = false
                }
            }
            guard !hasConfiguredInitialView else { return }
            hasConfiguredInitialView = true
            let start = initialStartPage
            selectedPage = start
            inputFocused = (start == 2)
            model.onClipboardInsert = { response in
                guard !response.payload.text.isEmpty else { return }
                selectedRange = model.insertClipboardText(response.payload.text, selection: selectedRange)
                selectionHead = selectedRange.location
                selectionAnchor = selectionHead
                showTextPage()
            }
        }
        .onChange(of: selectedPage) { page in
            if page != 0 { scrollMode = false; model.endDrag() }
            adjustingShortcuts = false
            if model.experimentTextMode {
                model.experimentEventHandler?("navigation", "page", nil, ["page_index": String(page)])
            }
            reachOffset = 0
            reachDragOrigin = nil
            latchedModifiers.removeAll()
            if page >= 3 {
                model.shortcuts.selectPage(page - 3)
                if model.experimentTextMode {
                    model.experimentEventHandler?("preset_changed", "preset", nil,
                                                  ["preset_index": String(page - 3)])
                }
            }
            if page == 2 { DispatchQueue.main.async { inputFocused = true } }
            else {
                inputFocused = false
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        }
        .onChange(of: pairing.pinRequest) { request in
            // Only one sheet can be presented; the PIN prompt takes precedence.
            // The editor re-claims first responder on every update while focused, which would
            // swallow keystrokes meant for the PIN field.
            if request != nil { showSettings = false; showPagePicker = false; inputFocused = false }
        }
        .onChange(of: model.session.connectionState) { state in
            if state != .connected { latchedModifiers.removeAll() }
        }
        .onChange(of: model.notice) { notice in
            if notice?.hasPrefix("PCへ送信しました") == true {
                let noticeID = UUID()
                sendSuccessNoticeID = noticeID
                showSendSuccessNotice = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    if sendSuccessNoticeID == noticeID { showSendSuccessNotice = false }
                }
            } else {
                showSendSuccessNotice = false
            }
            if let notice, UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: notice)
            }
        }
        .onChange(of: model.isTextSending) { sending in
            if sending && UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: "送信を確認中")
            }
        }
        .onChange(of: model.text) { value in
            if showClearUndo && !value.isEmpty { showClearUndo = false }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: statusSymbol).foregroundColor(statusColor).accessibilityHidden(true)
                Text(model.connectionLabel).font(.caption.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button { model.undoText() } label: { Image(systemName: "arrow.uturn.backward").font(.system(size: 20)).frame(width: 44, height: 44) }
                    .disabled(!model.canUndoText).accessibilityLabel("入力欄を元に戻す")
                Button { model.redoText() } label: { Image(systemName: "arrow.uturn.forward").font(.system(size: 20)).frame(width: 44, height: 44) }
                    .disabled(!model.canRedoText).accessibilityLabel("入力欄をやり直す")
                Button { showSettings = true } label: {
                    Image(systemName: "gearshape").font(.system(size: 20)).frame(width: 44, height: 44)
                }.accessibilityLabel("設定").disabled(model.experimentTextMode || model.experimentInputBlocked)
            }
            .buttonStyle(PocketButtonStyle(padding: 0))
        }.padding(.horizontal, 16).padding(.top, 4)
    }

    private var inputPage: some View {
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

    private var templatePage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("よく使うテンプレート").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text("MRU順").font(.caption).foregroundColor(PocketAppearance.secondary)
                }
                if model.templates.items.isEmpty {
                    Text("テンプレートはありません。設定から追加できます。")
                        .foregroundColor(PocketAppearance.secondary).frame(maxWidth: .infinity, minHeight: 180)
                } else {
                    LazyVGrid(columns: templateColumns, spacing: 10) {
                        ForEach(model.templates.items) { item in
                            Button {
                                model.insertTemplate(item)
                                let end = (model.text as NSString).length
                                selectedRange = NSRange(location: end, length: 0)
                                selectionHead = end
                                selectionAnchor = end
                                shiftSelection = false
                                showTextPage()
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                    Text(item.text.replacingOccurrences(of: "\n", with: " "))
                                        .font(.caption).foregroundColor(PocketAppearance.secondary).lineLimit(2)
                                }
                                .frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading)
                                .padding(10)
                            }
                            .buttonStyle(PocketButtonStyle(padding: 0))
                            .disabled(model.isTextSending || model.experimentTextMode || model.experimentInputBlocked)
                            .accessibilityLabel("\(item.title)、\(item.text)")
                            .accessibilityHint("文章の末尾へ追加してテキスト入力ページへ戻ります")
                        }
                    }
                }
            }.padding(16)
        }
        .accessibilityHint("上下にスクロールできます。左へスワイプするとテキスト入力ページへ移動します")
    }

    private var trackpadReceiverCompatible: Bool {
        model.session.supportsTrackpad
            && model.session.receiverVersion?.capabilities?.contains("trackpad_unacked_v1") == true
    }

    private var trackpadPage: some View {
        VStack(spacing: 10) {
            Text("トラックパッド").font(.headline).accessibilityAddTraits(.isHeader)
            if model.session.connectionState != .connected {
                Text("PC受信アプリに接続すると操作できます")
                    .font(.subheadline).foregroundColor(PocketAppearance.secondary)
            } else if model.session.receiverVersion == nil {
                Text("PC受信アプリの対応状況を確認しています")
                    .font(.subheadline).foregroundColor(PocketAppearance.secondary)
            } else if !trackpadReceiverCompatible {
                VStack(spacing: 8) {
                    Text("トラックパッドを使うにはPC受信アプリを更新してください")
                        .font(.subheadline).foregroundColor(PocketAppearance.secondary)
                    Link("ダウンロードページを開く",
                         destination: URL(string: "https://github.com/GooBitGitKome/pocket-keys/releases")!)
                        .buttonStyle(PocketButtonStyle())
                }
            }
            TrackpadTouchSurface(
                enabled: model.session.connectionState == .connected && trackpadReceiverCompatible && !model.isTextSending && !model.experimentInputBlocked,
                sensitivity: trackpadSensitivity,
                scrollMode: scrollMode,
                supportsDoubleTap: model.session.receiverVersion?.capabilities?.contains("trackpad_double_click_v1") == true,
                onMove: { model.movePointer($0, $1) },
                onScroll: { if !model.dragging && !model.dragTransition { model.scrollPointer($0, $1) } },
                onClick: { model.clickPointer($0) },
                onExitScrollMode: { scrollMode = false }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(minHeight: 160)
            .background(PocketAppearance.surface)
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(PocketAppearance.border))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("トラックパッド操作面")
            .accessibilityHint("一本指でカーソル移動、タップで左クリック、二本指でスクロール、二本指タップで右クリック")
            .disabled(model.session.connectionState != .connected || !trackpadReceiverCompatible || model.isTextSending || model.experimentInputBlocked)

            HStack(spacing: 10) {
                Button { scrollMode = false; model.toggleDrag() } label: {
                    Label(model.dragging ? "ドロップ" : "ドラッグ", systemImage: "hand.draw")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(PocketButtonStyle(selected: model.dragging))
                .disabled(!model.supportsDrag || model.dragTransition || model.session.connectionState != .connected)

                Button { model.endDrag(); scrollMode.toggle() } label: {
                    Label(scrollMode ? "スクロール中" : "スクロールモード", systemImage: "arrow.up.and.down")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(PocketButtonStyle(selected: scrollMode))
                .accessibilityValue(scrollMode ? "オン" : "オフ")
                .disabled(model.session.connectionState != .connected || !trackpadReceiverCompatible)
            }

            HStack(spacing: 10) {
                Button { model.clickPointer("left") } label: {
                    Label("左クリック", systemImage: "hand.tap")
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(PocketButtonStyle())
                .disabled(!trackpadReceiverCompatible || model.session.connectionState != .connected || model.isTextSending || model.experimentInputBlocked)
                Button { model.clickPointer("right") } label: {
                    Label("右クリック", systemImage: "hand.point.up.left")
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(PocketButtonStyle())
                .disabled(!trackpadReceiverCompatible || model.session.connectionState != .connected || model.isTextSending || model.experimentInputBlocked)
            }
            HStack(spacing: 10) {
                Button { model.scrollPointer(0, 120) } label: {
                    Label("上へスクロール", systemImage: "arrow.up")
                        .frame(maxWidth: .infinity, minHeight: 42)
                }
                .buttonStyle(PocketButtonStyle())
                .disabled(!trackpadReceiverCompatible || model.session.connectionState != .connected || model.isTextSending || model.experimentInputBlocked)
                Button { model.scrollPointer(0, -120) } label: {
                    Label("下へスクロール", systemImage: "arrow.down")
                        .frame(maxWidth: .infinity, minHeight: 42)
                }
                .buttonStyle(PocketButtonStyle())
                .disabled(!trackpadReceiverCompatible || model.session.connectionState != .connected || model.isTextSending || model.experimentInputBlocked)
            }
            HStack(spacing: 12) {
                Text("カーソル速度").font(.caption)
                Slider(value: $trackpadSensitivity, in: 0.5...3.0, step: 0.25)
                    .accessibilityLabel("カーソル速度")
                    .accessibilityValue(String(format: "%.2f", trackpadSensitivity))
            }
            HStack {
                Spacer()
                Button { showTextPage() } label: {
                    Label("テキスト入力へ戻る", systemImage: "text.cursor")
                }
                .buttonStyle(PocketButtonStyle())
            }
        }
        .padding(16)
        .sheet(isPresented: $model.showsDropActions) {
            if #available(iOS 16.0, *) {
                dropActionsDialog.presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            } else {
                dropActionsDialog
            }
        }
    }

    private var dropActionsDialog: some View {
        VStack(spacing: 10) {
            Text("ドロップ後の操作")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 4)

            dropActionButton("コピー", systemImage: "doc.on.doc") {
                model.performDropAction(.copy)
            }
            dropActionButton("カット", systemImage: "scissors") {
                model.performDropAction(.cut)
            }
            dropActionButton("ペースト", systemImage: "doc.on.clipboard") {
                model.performDropAction(.paste)
            }
            dropActionButton("右クリック", systemImage: "hand.point.up.left") {
                model.showsDropActions = false
                model.clickPointer("right")
            }

            Button { model.showsDropActions = false } label: {
                Text("閉じる")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(PocketButtonStyle())
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PocketAppearance.canvas)
    }

    private func dropActionButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 48)
        }
        .buttonStyle(PocketButtonStyle(kind: .primary, padding: 6))
    }

    private func shortcutPage(_ preset: ShortcutPreset) -> some View {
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

    private func pageControls(maxOffset: CGFloat) -> some View {
        HStack(spacing: 8) {
            Button { showTextPage() } label: { Image(systemName: "text.cursor").frame(width: 40, height: 48) }
                .buttonStyle(PocketButtonStyle(padding: 0)).accessibilityLabel("テキスト入力へ移動")
            reachabilityHandle(maxOffset: maxOffset)
            pageIndicator.frame(maxWidth: .infinity)
            reachabilityHandle(maxOffset: maxOffset)
            Button { selectedPage = 0 } label: { Image(systemName: "cursorarrow.motionlines").frame(width: 40, height: 48) }
                .buttonStyle(PocketButtonStyle(padding: 0)).accessibilityLabel("トラックパッドを開く")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(PocketAppearance.canvas)
    }

    private var pageIndicator: some View {
        let destinations = pageDestinations
        let count = destinations.count
        let currentPos = (destinations.firstIndex(where: { $0.index == selectedPage }) ?? 0) + 1
        return Button {
            showPagePicker = true
        } label: {
            VStack(spacing: 7) {
                // All supported pages must still fit between the two side controls.
                HStack(spacing: count > 8 ? 3 : 6) {
                    ForEach(destinations) { destination in
                        Capsule().fill(destination.index == selectedPage ? PocketAppearance.marker : PocketAppearance.border)
                            .frame(width: destination.index == selectedPage ? (count > 8 ? 12 : 16) : (count > 8 ? 4 : 7),
                                   height: count > 8 ? 5 : 7)
                    }
                }
                .accessibilityHidden(true)
                HStack(spacing: 4) {
                    Text("\(pageName)  \(currentPos)/\(count)")
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .font(.caption).foregroundColor(PocketAppearance.secondary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(PocketButtonStyle(kind: .row, padding: 0))
        .accessibilityLabel("\(pageName)、\(currentPos)/\(count)")
        .accessibilityHint("タップしてページ一覧を開きます。上下スワイプで前後のページへ移動できます")
        .accessibilityAdjustableAction { direction in
            let delta = direction == .increment ? 1 : -1
            let currentIdx = destinations.firstIndex(where: { $0.index == selectedPage }) ?? 0
            let nextIdx = min(count - 1, max(0, currentIdx + delta))
            if destinations.indices.contains(nextIdx) {
                selectedPage = destinations[nextIdx].index
            }
        }
    }

    private struct PageDestination: Identifiable {
        let index: Int
        let title: String
        var id: Int { index }
    }

    private var pageDestinations: [PageDestination] {
        [PageDestination(index: 1, title: "よく使うテンプレート"),
           PageDestination(index: 2, title: "テキスト入力")]
        + model.shortcuts.presets.enumerated().map { offset, preset in
            PageDestination(index: offset + 3, title: preset.name)
        }
    }

    private var pagePicker: some View {
        let destinations = pageDestinations
        return NavigationView {
            List(Array(destinations.enumerated()), id: \.element.id) { position, destination in
                Button {
                    selectedPage = destination.index
                    showPagePicker = false
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(destination.title).foregroundColor(PocketAppearance.text)
                            Text("ページ \(position + 1) / \(destinations.count)")
                                .font(.caption).foregroundColor(PocketAppearance.secondary)
                        }
                        Spacer()
                        if destination.index == selectedPage {
                            HStack(spacing: 6) {
                                Text("現在")
                                Image(systemName: "checkmark").accessibilityHidden(true)
                            }
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(PocketAppearance.marker)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PocketButtonStyle(kind: .row, selected: destination.index == selectedPage, padding: 8))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(destination.index == selectedPage ? .isSelected : [])
            }
            .navigationTitle("ページ一覧")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("閉じる") { showPagePicker = false }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private var pageName: String {
        if selectedPage == 0 { return "トラックパッド" }
        if selectedPage == 1 { return "よく使うテンプレート" }
        if selectedPage == 2 { return "テキスト入力" }
        let index = selectedPage - 3
        return model.shortcuts.presets.indices.contains(index) ? model.shortcuts.presets[index].name : "ショートカット"
    }

    private var sendControls: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                pageTransitionButton(delta: -1, label: "前のページ", symbol: "chevron.left")
                sendButton
                pageTransitionButton(delta: 1, label: "次のページ", symbol: "chevron.right")
            }
            if !model.canSend && !model.isTextSending && sendUnavailableReason != "PCに接続すると送信できます。" {
                Text(sendUnavailableReason).font(.caption).foregroundColor(PocketAppearance.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .background(PocketAppearance.canvas)
    }

    private func pageTransitionButton(delta: Int, label: String, symbol: String) -> some View {
        let minPage = 1
        let maxPage = model.shortcuts.presets.count + 2
        let destination = selectedPage + delta
        return Button {
            selectedPage = min(maxPage, max(minPage, destination))
        } label: {
            Image(systemName: symbol)
                .font(.headline)
                .frame(width: 48, height: 48)
        }
        .buttonStyle(PocketButtonStyle(padding: 0))
        .disabled(destination < minPage || destination > maxPage)
        .accessibilityLabel(label)
    }

    private func reachabilityHandle(maxOffset: CGFloat) -> some View {
        Button {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                reachOffset = reachOffset > 0 ? 0 : maxOffset
            }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: reachOffset > 0 ? "arrow.up.to.line" : "arrow.down.to.line")
                    .font(.system(size: 20, weight: .semibold)).accessibilityHidden(true)
                if !sizeCategory.isAccessibilityCategory {
                    Text(reachOffset > 0 ? "戻す" : "下げる").font(.caption2)
                }
            }
            .frame(width: 48).frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PocketButtonStyle(padding: 0))
        .accessibilityLabel(reachOffset > 0 ? "操作位置を標準に戻す" : "操作位置を下げる")
        .accessibilityValue(reachOffset > 0 ? "下げた位置" : "標準位置")
        .accessibilityHint("タップ、上下ドラッグ、または調整操作で位置を切り替えます。左右のボタンは同じ動作です")
        .accessibilityAdjustableAction { direction in
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                reachOffset = direction == .increment ? maxOffset : 0
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 8)
                .onChanged { value in
                    if reachDragOrigin == nil { reachDragOrigin = reachOffset }
                    let origin = reachDragOrigin ?? 0
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        reachOffset = min(maxOffset, max(0, origin + value.translation.height))
                    }
                }
                .onEnded { value in
                    let origin = reachDragOrigin ?? reachOffset
                    let destination = min(maxOffset, max(0, origin + value.translation.height))
                    reachDragOrigin = nil
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        reachOffset = destination
                    }
                }
        )
    }

    private var sendButton: some View {
        Button { model.sendText() } label: {
            HStack {
                if model.isTextSending { ProgressView().tint(PocketAppearance.onSelection) }
                else { Image(systemName: "paperplane.fill") }
                Text(model.isTextSending ? "送信を確認中…" : "PCへ送信")
            }
            .font(.headline).frame(maxWidth: .infinity, minHeight: 48)
        }
        .buttonStyle(PocketButtonStyle(kind: .primary, busy: model.isTextSending, padding: 0))
        .disabled(!model.canSend)
        .accessibilityHint("PCでの入力完了を確認した後に文章をクリアします")
        .padding(.vertical, 4)
    }

    private var statusColor: Color {
        switch model.session.connectionState {
        case .connected: return PocketAppearance.onSuccess
        case .connecting, .reconnecting: return PocketAppearance.secondary
        case .disconnected: return PocketAppearance.secondary
        }
    }

    private var statusSymbol: String {
        switch model.session.connectionState {
        case .connected: return "checkmark.circle"
        case .connecting, .reconnecting: return "arrow.triangle.2.circlepath"
        case .disconnected: return "circle.slash"
        }
    }

    private var sendUnavailableReason: String {
        if model.experimentInputBlocked { return "評価画面の案内を確認してください。" }
        if model.session.connectionState != .connected { return "PCに接続すると送信できます。" }
        return "文章を入力すると送信できます。"
    }

    private func showTextPage() {
        selectedPage = 2
        DispatchQueue.main.async {
            inputFocused = true
            editorAccessibilityFocused = true
        }
    }
}

private struct SelectionTextView: UIViewRepresentable {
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

private struct TrackpadTouchSurface: UIViewRepresentable {
    let enabled: Bool
    let sensitivity: Double
    let scrollMode: Bool
    let supportsDoubleTap: Bool
    let onMove: (Int, Int) -> Void
    let onScroll: (Int, Int) -> Void
    let onClick: (String) -> Void
    let onExitScrollMode: () -> Void

    func makeUIView(context: Context) -> TrackpadTouchView {
        let view = TrackpadTouchView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true
        return view
    }

    func updateUIView(_ view: TrackpadTouchView, context: Context) {
        view.enabled = enabled
        view.sensitivity = sensitivity
        view.scrollMode = scrollMode
        view.doubleTapEnabled = enabled && !scrollMode && supportsDoubleTap
        view.onMove = onMove
        view.onScroll = onScroll
        view.onClick = onClick
        view.onExitScrollMode = onExitScrollMode
    }
}

private final class TrackpadTouchView: UIView {
    var enabled = false
    var sensitivity = 1.5
    var scrollMode = false
    var onMove: ((Int, Int) -> Void)?
    var onScroll: ((Int, Int) -> Void)?
    var onClick: ((String) -> Void)?
    var onExitScrollMode: (() -> Void)?
    private var remainderX = 0.0
    private var remainderY = 0.0
    private var pan: UIPanGestureRecognizer!
    private var oneFingerTap: UITapGestureRecognizer!
    private var doubleTap: UITapGestureRecognizer!
    var doubleTapEnabled: Bool {
        get { doubleTap.isEnabled }
        set { doubleTap.isEnabled = newValue }
    }
    private var twoFingerTap: UITapGestureRecognizer!
    private var activeFingers = 1

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureGestures()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureGestures()
    }

    private func configureGestures() {
        isMultipleTouchEnabled = true
        pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 2
        pan.cancelsTouchesInView = false
        addGestureRecognizer(pan)

        oneFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleOneFingerTap))
        oneFingerTap.numberOfTouchesRequired = 1
        doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        oneFingerTap.require(toFail: doubleTap)
        twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap))
        twoFingerTap.numberOfTouchesRequired = 2
        for tap in [oneFingerTap!, twoFingerTap!, doubleTap!] {
            tap.cancelsTouchesInView = false
            tap.require(toFail: pan)
            addGestureRecognizer(tap)
        }
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        var ancestor = superview
        while let view = ancestor {
            if let scrollView = view as? UIScrollView {
                scrollView.panGestureRecognizer.require(toFail: pan)
            }
            ancestor = view.superview
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard enabled else { return }
        if gesture.state == .began {
            activeFingers = gesture.numberOfTouches
            remainderX = 0; remainderY = 0
        } else if gesture.state == .changed {
            let delta = gesture.translation(in: self)
            gesture.setTranslation(.zero, in: self)
            activeFingers = max(activeFingers, gesture.numberOfTouches)
            if scrollMode || gesture.numberOfTouches >= 2 {
                let dx = Int(delta.x.rounded())
                let dy = Int((-delta.y).rounded())
                if dx != 0 || dy != 0 { onScroll?(dx, dy) }
            } else {
                remainderX += delta.x * sensitivity
                remainderY += delta.y * sensitivity
                let dx = Int(remainderX.rounded(.towardZero))
                let dy = Int(remainderY.rounded(.towardZero))
                remainderX -= Double(dx); remainderY -= Double(dy)
                if dx != 0 || dy != 0 { onMove?(dx, dy) }
            }
        }
    }

    @objc private func handleOneFingerTap() {
        guard enabled else { return }
        if scrollMode { scrollMode = false; onExitScrollMode?() }
        else { onClick?("left") }
    }
    @objc private func handleDoubleTap() {
        if enabled && !scrollMode { onClick?("doubleLeft") }
    }

    @objc private func handleTwoFingerTap() { if enabled { onClick?("right") } }

}
