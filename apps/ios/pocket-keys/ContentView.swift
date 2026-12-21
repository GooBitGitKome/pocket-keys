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
    @AppStorage("largeShortcutButtons") private var largeShortcutButtons = false
    @AppStorage("shortcutVerticalPosition") private var shortcutVerticalPosition = 0.0
    @AppStorage("clearTextGestureEnabled") private var clearTextGestureEnabled = true
    @AppStorage("showTrackpadPage") private var showTrackpadPage = true
    @AppStorage("defaultStartPage") private var defaultStartPage = 2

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
                    TrackpadPageView(model: model, scrollMode: $scrollMode,
                                     trackpadSensitivity: $trackpadSensitivity) { showTextPage() }
                } else {
                    TabView(selection: $selectedPage) {
                        TemplatePageView(model: model, selectedRange: $selectedRange, selectionHead: $selectionHead,
                                         selectionAnchor: $selectionAnchor, shiftSelection: $shiftSelection) { showTextPage() }
                            .tag(1)
                        InputPageView(model: model, selectedRange: $selectedRange, selectionHead: $selectionHead,
                                      selectionAnchor: $selectionAnchor, shiftSelection: $shiftSelection,
                                      showClearUndo: $showClearUndo, inputFocused: $inputFocused,
                                      editorAccessibilityFocused: $editorAccessibilityFocused,
                                      clearTextGestureEnabled: clearTextGestureEnabled)
                            .tag(2)
                        ForEach(Array(model.shortcuts.presets.enumerated()), id: \.element.id) { index, preset in
                            ShortcutPageView(preset: preset, model: model, adjustingShortcuts: $adjustingShortcuts,
                                             shortcutVerticalPosition: $shortcutVerticalPosition,
                                             latchedModifiers: $latchedModifiers,
                                             largeShortcutButtons: largeShortcutButtons)
                                .tag(index + 3)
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
                    if selectedPage != 0 {
                        PageControls(model: model, selectedPage: $selectedPage, showPagePicker: $showPagePicker,
                                     reachOffset: $reachOffset, reachDragOrigin: $reachDragOrigin,
                                     maxOffset: geometry.size.height / 3) { showTextPage() }
                    }
                    if selectedPage == 2 { SendControls(model: model, selectedPage: $selectedPage) }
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
            PagePicker(model: model, selectedPage: $selectedPage, showPagePicker: $showPagePicker)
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
                Image(systemName: model.session.connectionState.statusSymbol)
                    .foregroundColor(model.session.connectionState.statusColor).accessibilityHidden(true)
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

    private func showTextPage() {
        selectedPage = 2
        DispatchQueue.main.async {
            inputFocused = true
            editorAccessibilityFocused = true
        }
    }
}
