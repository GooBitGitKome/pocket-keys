import Foundation
import Combine

@MainActor final class KeyboardModel: ObservableObject {
    @Published var text = "" {
        didSet {
            guard text != oldValue, !restoringText else { return }
            saveDraft()
            if experimentTextMode, text.count < oldValue.count {
                experimentEventHandler?("correction", "text_delete", nil,
                                        ["deleted_character_count": String(oldValue.count - text.count)])
            }
            textUndo.append(oldValue)
            if textUndo.count > 100 { textUndo.removeFirst() }
            textRedo.removeAll()
        }
    }
    @Published private(set) var isTextSending = false
    @Published private(set) var notice: String?
    @Published private(set) var isClipboardRequestPending = false
    @Published private(set) var pendingShortcutCount = 0
    @Published var studySyncStatus = ""
    @Published var studyPrompt = ""
    var studySynchronizer: StudySynchronizer?
    func synchronizeStudy(store: ExperimentStore) {
        if studySynchronizer == nil { studySynchronizer = StudySynchronizer(model: self, store: store) }
        studySynchronizer?.tick()
    }
    @Published var experimentTextMode = false
    @Published var experimentInputBlocked = false
    let session: SessionManager
    let shortcuts: ShortcutStore
    let history: SentTextHistoryStore
    let templates: PhraseTemplateStore
    private let draftStore: DraftStore?
    private let preferences: UserDefaults
    var savesHistory: Bool {
        get { preferences.object(forKey: "saveSentTextHistory") as? Bool ?? true }
        set { preferences.set(newValue, forKey: "saveSentTextHistory"); objectWillChange.send() }
    }
    private func saveDraft() {
        guard !experimentTextMode, !experimentInputBlocked else { return }
        if draftStore?.save(text) == false { notice = "下書きを保存できませんでした。アプリを閉じる前に文章を確認してください" }
    }
    private let logger: EventLogging
    private var subscriptions: Set<AnyCancellable> = []
    private var uncertainMessage: OutgoingMessage?
    private var textUndo: [String] = []
    private var textRedo: [String] = []
    private var restoringText = false
    private var pendingClipboardRequest: UUID?
    private var containsClipboardContent = false
    private var experimentMessageIDs: Set<UUID> = []
    private var pendingPointer: [(action: String, x: Int, y: Int)] = []
    @Published private(set) var dragging = false
    @Published private(set) var dragTransition = false
    @Published var showsDropActions = false
    private var showActionsOnRelease = false
    private var cancelAfterStart = false
    var supportsDrag: Bool {
        session.receiverVersion?.capabilities?.contains("trackpad_drag_v1") == true
    }
    private var pointerInFlight = false
    private var pointerFlushScheduled = false
    var onClipboardInsert: ((ClipboardTextMessage) -> Void)?
    var experimentEventHandler: ((String, String, UUID?, [String: String]) -> Void)?

    init(session: SessionManager, shortcuts: ShortcutStore? = nil, history: SentTextHistoryStore? = nil,
         templates: PhraseTemplateStore? = nil, logger: EventLogging? = nil,
         draftStore: DraftStore? = nil, preferences: UserDefaults = .standard) {
        self.draftStore = draftStore
        self.preferences = preferences
        let resolvedLogger = logger ?? EventLogger.shared
        self.session = session; self.shortcuts = shortcuts ?? ShortcutStore()
        self.logger = resolvedLogger
        self.history = history ?? SentTextHistoryStore(logger: resolvedLogger)
        self.templates = templates ?? PhraseTemplateStore(logger: resolvedLogger)
        text = draftStore?.load() ?? ""
        if !text.isEmpty { notice = "下書きを復元しました。再送する前にPC側の入力内容を確認してください" }
        session.onClipboardText = { [weak self] message in
            guard let self, self.pendingClipboardRequest == message.id else { return }
            self.pendingClipboardRequest = nil
            self.isClipboardRequestPending = false
            self.onClipboardInsert?(message)
        }
        session.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        session.$connectionState.sink { [weak self] state in
            if state != .connected {
                self?.pendingPointer.removeAll()
                self?.dragging = false
                self?.dragTransition = false
                self?.showsDropActions = false
                self?.showActionsOnRelease = false
                self?.cancelAfterStart = false
            }
        }.store(in: &subscriptions)
        self.shortcuts.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        self.history.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        self.templates.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
    }
    var canSend: Bool { !text.isEmpty && !isTextSending && !experimentInputBlocked && session.connectionState == .connected }
    var canUndoText: Bool { !textUndo.isEmpty }
    var canRedoText: Bool { !textRedo.isEmpty }
    func movePointer(_ dx: Int, _ dy: Int) { queuePointer("move", dx, dy) }
    func scrollPointer(_ dx: Int, _ dy: Int) { queuePointer("scroll", dx, dy) }
    func toggleDrag() {
        guard supportsDrag, session.connectionState == .connected, !dragTransition,
              !isTextSending, !experimentInputBlocked, session.studyInputContext == nil else { return }
        if dragging {
            endDrag(showActions: true)
        } else {
            guard pendingPointer.count < 32 else { return }
            showsDropActions = false
            dragTransition = true
            pendingPointer.append(("dragStart", 0, 0))
            flushPointerNow()
        }
    }

    func endDrag(showActions: Bool = false) {
        if !showActions { showsDropActions = false; showActionsOnRelease = false }
        if dragTransition {
            if !dragging { cancelAfterStart = true }
            return
        }
        guard dragging, session.connectionState == .connected else { return }
        showActionsOnRelease = showActions
        dragTransition = true
        pendingPointer.append(("dragEnd", 0, 0))
        flushPointerNow()
    }

    func performDropAction(_ command: InputCommand) {
        guard showsDropActions, [.copy, .cut, .paste].contains(command),
              session.connectionState == .connected, !isTextSending,
              !experimentInputBlocked, session.studyInputContext == nil else { return }
        showsDropActions = false
        session.enqueue(.command(command)) { [weak self] result in
            if case .failure(let error) = result { self?.notice = error.localizedDescription }
        }
    }

    func clickPointer(_ button: String) {
        guard !dragging, !dragTransition else { return }
        guard session.studyInputContext == nil, !experimentInputBlocked, session.supportsTrackpad, session.connectionState == .connected else { return }
        if experimentTextMode {
            experimentEventHandler?("pointer_click", "pointer", nil, ["button": button])
        }
        guard ["left", "right", "middle", "doubleLeft"].contains(button) else { return }
        guard pendingPointer.count < 32 else { notice = SendFailure.queueFull.localizedDescription; return }
        pendingPointer.append(("click:" + button, 0, 0))
        flushPointerNow()
    }
    private func queuePointer(_ action: String, _ dx: Int, _ dy: Int) {
        guard session.studyInputContext == nil, !experimentInputBlocked, session.supportsTrackpad, session.connectionState == .connected,
              !isTextSending, (dx != 0 || dy != 0) else { return }
        if pendingPointer.last?.action == action {
            let previous = pendingPointer.removeLast()
            pendingPointer.append((action, min(10000, max(-10000, previous.x + dx)),
                                   min(10000, max(-10000, previous.y + dy))))
        } else if pendingPointer.count < 32 {
            pendingPointer.append((action, min(10000, max(-10000, dx)), min(10000, max(-10000, dy))))
        }
        schedulePointerFlush()
    }
    private func schedulePointerFlush() {
        guard !pointerFlushScheduled, !pointerInFlight, !pendingPointer.isEmpty else { return }
        pointerFlushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) { [weak self] in
            Task { @MainActor in self?.flushPointerNow() }
        }
    }
    private func flushPointerNow() {
        pointerFlushScheduled = false
        guard !pointerInFlight, !pendingPointer.isEmpty else { return }
        guard session.supportsTrackpad, session.connectionState == .connected, !isTextSending else {
            pendingPointer.removeAll(); return
        }
        var item = pendingPointer.removeFirst()
        let dx = min(2000, max(-2000, item.x))
        let dy = min(2000, max(-2000, item.y))
        item.x -= dx; item.y -= dy
        if item.x != 0 || item.y != 0 { pendingPointer.insert(item, at: 0) }
        let message: OutgoingMessage
        if item.action == "dragStart" || item.action == "dragEnd" {
            message = OutgoingMessage(id: UUID(), type: .pointer, payload: MessagePayload(action: item.action))
        } else if item.action.hasPrefix("click:") {
            message = .pointerClick(String(item.action.dropFirst(6)))
        } else {
            message = item.action == "move" ? .pointerMove(dx, dy) : .pointerScroll(dx, dy)
        }
        pointerInFlight = true
        session.enqueue(message) { [weak self] result in
            guard let self else { return }
            self.pointerInFlight = false
            if item.action == "dragStart" || item.action == "dragEnd" {
                self.dragTransition = false
                guard self.session.connectionState == .connected else { return }
                if case .success = result {
                    self.dragging = item.action == "dragStart"
                    if self.dragging && self.cancelAfterStart {
                        self.cancelAfterStart = false
                        self.endDrag()
                    } else if !self.dragging {
                        self.showsDropActions = self.showActionsOnRelease
                        self.showActionsOnRelease = false
                    }
                } else if item.action == "dragStart" {
                    self.dragging = true
                    self.endDrag()
                    return
                }
            }
            if case .failure(let error) = result {
                self.pendingPointer.removeAll()
                self.dragTransition = false
                self.notice = error.localizedDescription
                if self.dragging && item.action != "dragEnd" { self.endDrag() }
            } else {
                self.schedulePointerFlush()
            }
        }
    }
    func undoText() {
        guard let previous = textUndo.popLast() else { return }
        if experimentTextMode { experimentEventHandler?("correction", "text_undo", nil, [:]) }
        textRedo.append(text); restoreText(previous)
    }
    func redoText() {
        guard let next = textRedo.popLast() else { return }
        if experimentTextMode { experimentEventHandler?("correction", "text_redo", nil, [:]) }
        textUndo.append(text); restoreText(next)
    }
    func clearText() {
        guard !text.isEmpty else { return }
        if experimentTextMode { experimentEventHandler?("correction", "clear_text", nil, [:]) }
        text = ""
    }
    func prepareForExperiment() {
        text = ""
        textUndo.removeAll()
        textRedo.removeAll()
        uncertainMessage = nil
        containsClipboardContent = false
    }
    func insertClipboardText(_ value: String, selection: NSRange) -> NSRange {
        let source = text as NSString
        let safeLocation = min(max(0, selection.location), source.length)
        let safeLength = min(max(0, selection.length), source.length - safeLocation)
        let range = NSRange(location: safeLocation, length: safeLength)
        text = source.replacingCharacters(in: range, with: value)
        containsClipboardContent = true
        return NSRange(location: safeLocation + (value as NSString).length, length: 0)
    }
    private func restoreText(_ value: String) {
        restoringText = true; text = value; restoringText = false; saveDraft()
    }
    var connectionLabel: String {
        if let detail = session.connectionDetail { return detail }
        switch session.connectionState {
        case .connected: return "PC接続中"
        case .connecting: return "接続しています…"
        case .reconnecting: return "再接続中…"
        case .disconnected: return "未接続・PCで受信アプリを起動"
        }
    }
    func sendText() {
        guard canSend else { return }
        let snapshot = text
        let message = uncertainMessage?.payload.text == snapshot ? uncertainMessage! : session.textMessage(snapshot)
        let experimentSend = experimentTextMode || experimentMessageIDs.contains(message.id)
        if experimentTextMode {
            experimentMessageIDs.insert(message.id)
            experimentEventHandler?("text_send_started", "text", message.id,
                                    ["character_count": String(snapshot.count)])
        }
        isTextSending = true; notice = nil
        session.enqueue(message) { [weak self] result in
            guard let self else { return }
            self.isTextSending = false
            switch result {
            case .success:
                let historySaved = !self.savesHistory || experimentSend || self.containsClipboardContent ||
                    self.history.append(id: message.id, text: snapshot)
                if experimentSend {
                    self.experimentEventHandler?("text_send_succeeded", "text", message.id,
                                                 ["character_count": String(snapshot.count)])
                }
                self.experimentMessageIDs.remove(message.id)
                if self.text == snapshot { self.text = "" }
                self.containsClipboardContent = false
                self.uncertainMessage = nil
                self.notice = historySaved ? "PCへ送信しました" : "PCへ送信しましたが、履歴を保存できませんでした"
            case .failure(let error):
                if experimentSend {
                    self.experimentEventHandler?("communication_error", "text", message.id,
                                                 ["error_code": String(describing: error)])
                }
                switch error {
                case .timeout, .transport, .disconnected: self.uncertainMessage = message
                default:
                    self.uncertainMessage = nil
                    self.experimentMessageIDs.remove(message.id)
                }
                self.notice = error.localizedDescription
            }
        }
    }
    func restore(_ item: SentTextHistoryItem) {
        guard !isTextSending, !experimentInputBlocked else { return }
        text = item.text
        containsClipboardContent = false
        uncertainMessage = nil
        var event = OperationEvent("history_item_selected")
        event.text_length = item.text.count
        logger.record(event)
    }
    func historyOpened() { logger.record(OperationEvent("history_opened")) }
    func insertTemplate(_ item: PhraseTemplate) {
        guard !isTextSending, !experimentInputBlocked else { return }
        if experimentTextMode {
            experimentEventHandler?("template_insert", "template", nil, ["template_id": item.id.uuidString])
        }
        if text.isEmpty {
            text = item.text
        } else {
            if !text.hasSuffix("\n") { text.append("\n") }
            text.append(item.text)
        }
        uncertainMessage = nil
        _ = templates.markUsed(id: item.id)
    }
    func sendEmptyEditorKey(_ command: InputCommand) {
        guard text.isEmpty, command == .backspace || command == .enter,
              session.connectionState == .connected, session.studyInputContext == nil,
              !isTextSending, !experimentInputBlocked else { return }
        let message = OutgoingMessage.command(command)
        notice = nil
        pendingShortcutCount += 1
        session.enqueue(message) { [weak self] result in
            guard let self else { return }
            self.pendingShortcutCount = max(0, self.pendingShortcutCount - 1)
            if case .failure(let error) = result { self.notice = error.localizedDescription }
        }
    }
    func press(_ shortcut: Shortcut, presetID: UUID, additionalModifiers: [KeyModifier] = []) {
        guard session.studyInputContext == nil, !isTextSending, !experimentInputBlocked else { return }
        var message: OutgoingMessage?
        if shortcut.kind == .command, shortcut.command == .copy, session.supportsClipboardTransfer {
            guard pendingClipboardRequest == nil else { return }
            message = .clipboardRequest()
            pendingClipboardRequest = message?.id
            isClipboardRequestPending = true
        } else {
            if shortcut.kind == .command, [.findReplace, .bold, .italic, .underline, .link, .print, .saveAs, .cellFormat].contains(shortcut.command), !session.supportsOfficeShortcuts {
                notice = "Office操作には最新版のPC受信アプリが必要です"
                return
            }
            message = shortcut.message()
        }
        guard var outgoing = message else { return }
        let cursorKeys: [InputCommand: String] = [
            .cursorLeft: "left", .cursorDown: "down", .cursorUp: "up", .cursorRight: "right"
        ]
        if outgoing.type == .command, let command = outgoing.payload.command,
           let key = cursorKeys[command], !additionalModifiers.isEmpty {
            outgoing = .combination(additionalModifiers, key: key)
        } else if outgoing.type == .keyCombination, !additionalModifiers.isEmpty {
            let modifiers = (outgoing.payload.modifiers ?? []) + additionalModifiers
            outgoing = .combination(KeyModifier.allCases.filter { modifiers.contains($0) },
                                    key: outgoing.payload.key ?? "")
        }
        if outgoing.type == .keyCombination, let modifiers = outgoing.payload.modifiers, modifiers.contains(.primary) {
            outgoing = .combination(modifiers.map { $0 == .primary ? session.primaryModifier : $0 },
                                    key: outgoing.payload.key ?? "")
        }
        var event = OperationEvent("shortcut_pressed")
        event.preset_id = presetID; event.shortcut_id = shortcut.id; logger.record(event)
        if experimentTextMode {
            experimentEventHandler?("shortcut", shortcut.kind == .command ? "command" : "key_combination",
                                    outgoing.id, ["category": shortcut.kind == .command ? shortcut.command.rawValue : "configured_key"])
        }
        notice = nil
        let isShortcut = outgoing.type == .command || outgoing.type == .keyCombination
        if isShortcut { pendingShortcutCount += 1 }
        session.enqueue(outgoing) { [weak self] result in
            if isShortcut, let self { self.pendingShortcutCount = max(0, self.pendingShortcutCount - 1) }
            if case .failure(let error) = result {
                if let self, self.pendingClipboardRequest == outgoing.id {
                    self.pendingClipboardRequest = nil; self.isClipboardRequestPending = false
                }
                self?.notice = error.localizedDescription
            }
        }
    }
}
