import XCTest
@testable import VirtualKeyboardCore

final class ModelTests: XCTestCase {
    private struct SavedPresets: Codable {
        let presets: [ShortcutPreset]
        let selectedID: UUID
    }
    @MainActor private func store() -> ShortcutStore {
        let name = "VirtualKeyboardTests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return ShortcutStore(defaults: defaults, logger: RecordingLogger())
    }
    @MainActor private func history() -> SentTextHistoryStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VirtualKeyboardTests.\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return SentTextHistoryStore(fileURL: directory.appendingPathComponent("history.json"), logger: RecordingLogger())
    }
    @MainActor private func waitForSentCount(_ count: Int, transport: FakeTransport) async throws {
        for _ in 0..<100 {
            if transport.sent.count >= count { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Timed out waiting for \(count) sent pointer actions; received \(transport.sent.count)")
    }
    @MainActor func testPersistedDraftRestoresWithoutSendingAndClearsOnlyOnACK() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let draft = DraftStore(fileURL: directory.appendingPathComponent("draft.json"))
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        let model = KeyboardModel(session: session, shortcuts: store(), history: history(), logger: RecordingLogger(), draftStore: draft)
        model.text = "下書き👋"
        XCTAssertEqual(draft.load(), "下書き👋")
        let restoredTransport = FakeTransport()
        let restored = KeyboardModel(session: SessionManager(transport: restoredTransport), shortcuts: store(),
                                     history: history(), logger: RecordingLogger(), draftStore: draft)
        XCTAssertEqual(restored.text, "下書き👋")
        XCTAssertNotNil(restored.notice)
        XCTAssertTrue(restoredTransport.sent.isEmpty)
        session.start(); model.sendText()
        XCTAssertEqual(draft.load(), "下書き👋")
        transport.ack(transport.sent.last!.id)
        XCTAssertEqual(draft.load(), "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("draft.json").path))
    }

    @MainActor func testUndoPersistsAndExperimentTextNeverEntersDraft() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let draft = DraftStore(fileURL: directory.appendingPathComponent("draft.json"))
        let model = KeyboardModel(session: SessionManager(transport: FakeTransport()), shortcuts: store(),
                                  history: history(), logger: RecordingLogger(), draftStore: draft)
        model.text = "ordinary"; model.clearText(); model.undoText()
        XCTAssertEqual(draft.load(), "ordinary")
        model.prepareForExperiment()
        model.experimentTextMode = true
        model.text = "PRIVATE STUDY RESPONSE"
        model.clearText(); model.undoText()
        XCTAssertEqual(draft.load(), "")
    }

    @MainActor func testDisablingHistoryPreservesExistingEntriesAndSurvivesReload() async {
        let name = "VirtualKeyboardTests.\(UUID())"
        let preferences = UserDefaults(suiteName: name)!
        defer { preferences.removePersistentDomain(forName: name) }
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        let savedHistory = history()
        _ = savedHistory.append(id: UUID(), text: "existing")
        let model = KeyboardModel(session: session, shortcuts: store(), history: savedHistory,
                                  logger: RecordingLogger(), preferences: preferences)
        XCTAssertTrue(model.savesHistory)
        model.savesHistory = false
        session.start(); model.text = "do not retain"; model.sendText()
        transport.ack(transport.sent.last!.id)
        XCTAssertEqual(model.text, "")
        XCTAssertEqual(savedHistory.items.map(\.text), ["existing"])
        let reloaded = KeyboardModel(session: session, shortcuts: store(), history: savedHistory,
                                     logger: RecordingLogger(), preferences: preferences)
        XCTAssertFalse(reloaded.savesHistory)
    }

    @MainActor func testFixedTemplateOrderPersistsWithoutChangingTemplateFormat() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let name = "VirtualKeyboardTests.\(UUID())"
        let preferences = UserDefaults(suiteName: name)!
        defer { preferences.removePersistentDomain(forName: name) }
        let url = directory.appendingPathComponent("templates.json")
        let templates = PhraseTemplateStore(fileURL: url, logger: RecordingLogger(), preferences: preferences)
        let original = templates.items.map(\.id)
        let selected = original.last!
        templates.keepsOrder = true
        XCTAssertTrue(templates.markUsed(id: selected))
        XCTAssertEqual(templates.items.map(\.id), original)
        let restored = PhraseTemplateStore(fileURL: url, logger: RecordingLogger(), preferences: preferences)
        XCTAssertTrue(restored.keepsOrder)
        XCTAssertEqual(restored.items.map(\.id), original)
        restored.keepsOrder = false
        XCTAssertTrue(restored.markUsed(id: selected))
        XCTAssertEqual(restored.items.first?.id, selected)
    }

    @MainActor func testDraftWriteFailureIsVisibleWithoutDiscardingText() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let blocker = directory.appendingPathComponent("file")
        try! Data().write(to: blocker)
        let model = KeyboardModel(session: SessionManager(transport: FakeTransport()), shortcuts: store(),
                                  history: history(), logger: RecordingLogger(),
                                  draftStore: DraftStore(fileURL: blocker.appendingPathComponent("draft.json")))
        model.text = "retain in memory"
        XCTAssertEqual(model.text, "retain in memory")
        XCTAssertTrue(model.notice?.contains("下書きを保存できません") == true)
    }

    @MainActor func testDraftClearedOnlyAfterACKAndDoubleTapIgnored() async {
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        let history = history()
        let model = KeyboardModel(session: session, shortcuts: store(), history: history, logger: RecordingLogger())
        transport.onStatus?("Bluetoothがオフです")
        XCTAssertEqual(model.connectionLabel, "Bluetoothがオフです")
        transport.onStatus?(nil)
        session.start(); model.text = "日本語👋"; model.sendText(); model.sendText()
        XCTAssertEqual(transport.sent.count, 1); XCTAssertEqual(model.text, "日本語👋")
        XCTAssertTrue(model.isTextSending); XCTAssertFalse(model.canSend)
        transport.ack(transport.sent[0].id)
        XCTAssertEqual(model.text, ""); XCTAssertFalse(model.isTextSending)
        XCTAssertEqual(history.items.map(\.text), ["日本語👋"])
    }
    @MainActor func testEmptyEditorKeysUseOrderedShortcutQueueAndRespectRestrictions() async {
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        let history = history()
        let model = KeyboardModel(session: session, shortcuts: store(), history: history, logger: RecordingLogger())
        model.sendEmptyEditorKey(.backspace)
        XCTAssertTrue(transport.sent.isEmpty)
        session.start()
        model.sendEmptyEditorKey(.backspace)
        model.sendEmptyEditorKey(.enter)
        XCTAssertEqual(transport.sent.map(\.payload.command), [.backspace])
        XCTAssertEqual(model.pendingShortcutCount, 2)
        transport.ack(transport.sent[0].id)
        XCTAssertEqual(transport.sent.map(\.payload.command), [.backspace, .enter])
        transport.ack(transport.sent[1].id)
        XCTAssertEqual(model.pendingShortcutCount, 0)
        XCTAssertTrue(history.items.isEmpty)
        model.text = "draft"
        model.sendEmptyEditorKey(.enter)
        model.text = ""
        model.experimentInputBlocked = true
        model.sendEmptyEditorKey(.backspace)
        XCTAssertEqual(transport.sent.count, 2)
    }

    func testEmptyEditorKeyDetectorProtectsTextAndIMEComposition() {
        XCTAssertEqual(EmptyEditorKeyDetector.deletionCommand(currentText: "", hasMarkedText: false), .backspace)
        XCTAssertEqual(EmptyEditorKeyDetector.replacementCommand(currentText: "", replacementText: "\n",
                                                                  hasMarkedText: false), .enter)

        XCTAssertNil(EmptyEditorKeyDetector.deletionCommand(currentText: "a", hasMarkedText: false))
        XCTAssertNil(EmptyEditorKeyDetector.replacementCommand(currentText: "a", replacementText: "\n",
                                                                 hasMarkedText: false))
        XCTAssertNil(EmptyEditorKeyDetector.deletionCommand(currentText: "", hasMarkedText: true))
        XCTAssertNil(EmptyEditorKeyDetector.replacementCommand(currentText: "", replacementText: "\n",
                                                                 hasMarkedText: true))
        XCTAssertNil(EmptyEditorKeyDetector.replacementCommand(currentText: "", replacementText: "x",
                                                                 hasMarkedText: false))
    }

    @MainActor func testEmptyEditorKeyTimeoutFailsQueuedKey() async {
        let transport = FakeTransport(); let clock = FakeScheduler()
        let session = SessionManager(transport: transport, scheduler: clock, logger: RecordingLogger())
        let model = KeyboardModel(session: session, shortcuts: store(), history: history(), logger: RecordingLogger())
        session.start()
        model.sendEmptyEditorKey(.backspace)
        model.sendEmptyEditorKey(.enter)
        clock.fire(); clock.fire(); clock.fire()
        XCTAssertEqual(model.pendingShortcutCount, 0)
        XCTAssertEqual(transport.sent.map(\.payload.command), [.backspace, .backspace, .backspace])
        XCTAssertNotNil(model.notice)
    }

    @MainActor func testPointerImmediateSendAndCoalescingDuringStalledTransport() async {
        let transport = FakeTransport()
        transport.autoComplete = false
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        let model = KeyboardModel(session: session, shortcuts: store(), history: history(), logger: RecordingLogger())
        session.start()
        transport.onPeerVersion?(PeerVersionInfo(protocolVersion: 2, specificationVersion: "2.7",
            applicationVersion: "0.2.0", buildNumber: nil, platform: "macOS",
            capabilities: ["trackpad", "trackpad_unacked_v1"]))
        model.movePointer(1, 0)
        XCTAssertEqual(transport.sent.count, 1, "First movement must be sent immediately")
        for _ in 0..<100 { model.movePointer(1, 0) }
        model.clickPointer("left")
        XCTAssertEqual(transport.sent.count, 1)
        transport.pendingCompletion?(.success(()))
        XCTAssertEqual(transport.sent.map(\.payload.action), ["move", "move"])
        XCTAssertEqual(transport.sent[1].payload.x, 100)
        transport.pendingCompletion?(.success(()))
        XCTAssertEqual(transport.sent.map(\.payload.action), ["move", "move", "click"])
    }

    @MainActor func testPendingPointerMovementPrecedesClick() async throws {
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        let model = KeyboardModel(session: session, shortcuts: store(), history: history(), logger: RecordingLogger())
        session.start()
        transport.onPeerVersion?(PeerVersionInfo(protocolVersion: 2, specificationVersion: "2.7",
            applicationVersion: "0.1.0", buildNumber: nil, platform: "macOS", capabilities: ["trackpad"]))
        model.movePointer(10, 0)
        try await waitForSentCount(1, transport: transport)
        XCTAssertEqual(transport.sent.count, 1)
        model.movePointer(5, 0)
        model.clickPointer("left")
        XCTAssertEqual(transport.sent.count, 1)
        transport.ack(transport.sent[0].id)
        try await waitForSentCount(2, transport: transport)
        XCTAssertEqual(transport.sent.count, 2)
        XCTAssertEqual(transport.sent[1].payload.action, "move")
        transport.ack(transport.sent[1].id)
        try await waitForSentCount(3, transport: transport)
        XCTAssertEqual(transport.sent.count, 3)
        XCTAssertEqual(transport.sent[2].payload.action, "click")
    }

    @MainActor func testShortcutPendingAndTimeoutNotice() async {
        let transport = FakeTransport(); let clock = FakeScheduler()
        let session = SessionManager(transport: transport, scheduler: clock, logger: RecordingLogger())
        let model = KeyboardModel(session: session, shortcuts: store(), history: history(), logger: RecordingLogger())
        session.start()
        model.press(Shortcut(command: .backspace), presetID: UUID())
        XCTAssertEqual(model.pendingShortcutCount, 1)
        transport.ack(transport.sent[0].id)
        XCTAssertEqual(model.pendingShortcutCount, 0)
        XCTAssertNil(model.notice)

        model.press(Shortcut(command: .backspace), presetID: UUID())
        model.press(Shortcut(command: .backspace), presetID: UUID())
        XCTAssertEqual(model.pendingShortcutCount, 2)
        clock.fire(); clock.fire(); clock.fire()
        XCTAssertEqual(model.pendingShortcutCount, 0)
        XCTAssertTrue(model.notice?.contains("PCを確認してから再試行") == true)
        XCTAssertEqual(transport.sent.count, 4)
    }
    @MainActor func testShortcutDisconnectClearsPendingWithVisibleFailure() async {
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        let model = KeyboardModel(session: session, shortcuts: store(), history: history(), logger: RecordingLogger())
        session.start()
        model.press(Shortcut(command: .backspace), presetID: UUID())
        model.press(Shortcut(command: .backspace), presetID: UUID())
        XCTAssertEqual(model.pendingShortcutCount, 2)
        session.stop()
        XCTAssertEqual(model.pendingShortcutCount, 0)
        XCTAssertTrue(model.notice?.contains("接続") == true)
    }
    @MainActor func testExperimentSendSkipsTextHistoryAndConventionalSessionBlocksSending() async {
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        let history = history()
        let logger = RecordingLogger()
        let model = KeyboardModel(session: session, shortcuts: store(), history: history, logger: logger)
        session.start()
        model.experimentTextMode = true
        model.text = "実験用の文章"
        model.sendText()
        transport.ack(transport.sent.last!.id)
        XCTAssertTrue(history.items.isEmpty)
        let operationLog = String(decoding: try! JSONEncoder().encode(logger.events), as: UTF8.self)
        XCTAssertFalse(operationLog.contains("実験用の文章"))

        model.experimentInputBlocked = true
        model.text = "draft"
        XCTAssertFalse(model.canSend)
        model.press(Shortcut(command: .enter), presetID: UUID())
        XCTAssertEqual(transport.sent.count, 1)
    }
    @MainActor func testFailureRetainsTextAndExplicitRetryKeepsUncertainID() async {
        let transport = FakeTransport(); let clock = FakeScheduler()
        let session = SessionManager(transport: transport, scheduler: clock, logger: RecordingLogger())
        let history = history()
        let model = KeyboardModel(session: session, shortcuts: store(), history: history, logger: RecordingLogger())
        session.start(); model.text = "keep this"; model.sendText()
        clock.fire(); clock.fire(); clock.fire()
        XCTAssertEqual(model.text, "keep this"); XCTAssertTrue(model.canSend)
        XCTAssertTrue(history.items.isEmpty)
        model.sendText()
        XCTAssertEqual(transport.sent.last?.id, transport.sent.first?.id)
        transport.ack(transport.sent.last!.id); XCTAssertEqual(model.text, "")
    }
    @MainActor func testACKNeverErasesNewerDraft() async {
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        let history = history()
        let model = KeyboardModel(session: session, shortcuts: store(), history: history, logger: RecordingLogger())
        session.start(); model.text = "old"; model.sendText(); model.text = "new"
        transport.ack(transport.sent[0].id); XCTAssertEqual(model.text, "new")
        XCTAssertEqual(history.items.first?.text, "old")
    }
    @MainActor func testPresetPersistenceAndPageChangeDoesNotSend() async {
        let name = "VirtualKeyboardTests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = ShortcutStore(defaults: defaults, logger: RecordingLogger())
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        _ = KeyboardModel(session: session, shortcuts: store, history: history(), logger: RecordingLogger())
        session.start(); store.selectPage(2)
        var custom = store.presets[2]; custom.name = "My shortcuts"
        XCTAssertTrue(store.save(custom))
        let restored = ShortcutStore(defaults: defaults, logger: RecordingLogger())
        XCTAssertEqual(restored.currentPage, 2); XCTAssertEqual(restored.presets[2], custom)
        XCTAssertTrue(transport.sent.isEmpty)
    }
    @MainActor func testLatchedModifiersApplyToCursorAndMergeWithConfiguredCombination() async throws {
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        let model = KeyboardModel(session: session, shortcuts: store(), history: history(), logger: RecordingLogger())
        session.start()

        model.press(Shortcut(command: .cursorLeft), presetID: UUID(), additionalModifiers: [.shift, .ctrl])
        XCTAssertEqual(transport.sent.last?.type, .keyCombination)
        XCTAssertEqual(transport.sent.last?.payload.modifiers, [.shift, .ctrl])
        XCTAssertEqual(transport.sent.last?.payload.key, "left")
        transport.ack(transport.sent.last!.id)

        var custom = Shortcut()
        custom.kind = .keyCombination; custom.label = "Alt+X"; custom.modifiers = [.alt]; custom.key = "x"
        model.press(custom, presetID: UUID(), additionalModifiers: [.shift])
        XCTAssertEqual(transport.sent.last?.payload.modifiers, [.alt, .shift])
        XCTAssertEqual(transport.sent.last?.payload.key, "x")
    }
    @MainActor func testPresetValidationAndCorruptStorageRecovery() async {
        let name = "VirtualKeyboardTests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(Data("corrupt".utf8), forKey: "virtualkeyboard.presets.v2")
        let store = ShortcutStore(defaults: defaults, logger: RecordingLogger())
        XCTAssertEqual(store.presets.count, 3)
        XCTAssertEqual(store.presets[0].slots.map(\.command), ShortcutPreset.defaults[0].slots.map(\.command))
        XCTAssertEqual(store.presets[0].slots[9].kind, .keyCombination)
        XCTAssertEqual(store.presets[0].slots[9].label, "Shift+Tab")
        var invalid = ShortcutPreset(name: " ")
        XCTAssertFalse(store.save(invalid))
        invalid.name = "OK"; invalid.slots.removeLast()
        XCTAssertFalse(store.save(invalid))
        var shortcut = Shortcut(); shortcut.kind = .keyCombination; shortcut.label = "Example"; shortcut.key = "f5"
        XCTAssertTrue(shortcut.isValid)
        shortcut.key = "invalid"; XCTAssertFalse(shortcut.isValid)
    }
    @MainActor func testUntouchedBasicPresetMovesCursorKeysToBottomRow() throws {
        let name = "VirtualKeyboardTests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        var previousSlots: [Shortcut] = [
            .init(command: .copy), .init(command: .paste), .init(command: .cut), .init(command: .selectAll),
            .init(command: .undo), .init(command: .redo), .init(command: .save), .init(command: .find),
            .init(command: .cursorUp), .init(command: .cursorDown), .init(command: .cursorLeft), .init(command: .cursorRight),
            .init(command: .tab)
        ]
        var shiftTab = Shortcut()
        shiftTab.label = "Shift+Tab"; shiftTab.kind = .keyCombination; shiftTab.modifiers = [.shift]; shiftTab.key = "tab"
        previousSlots += [shiftTab, .init(command: .enter), .init(command: .backspace)]
        let previous = ShortcutPreset(name: "基本操作", slots: previousSlots)
        defaults.set(try JSONEncoder().encode(SavedPresets(presets: [previous], selectedID: previous.id)),
                     forKey: "virtualkeyboard.presets.v2.4")

        let refreshed = ShortcutStore(defaults: defaults, logger: RecordingLogger())
        XCTAssertEqual(Array(refreshed.presets[0].slots.suffix(4)).map(\.command),
                       [.cursorUp, .cursorDown, .cursorLeft, .cursorRight])
        XCTAssertEqual(refreshed.presets[0].slots[8].command, .tab)
    }
    @MainActor func testLegacyTwelveSlotPresetsMigrateWithoutLosingCustomContent() throws {
        let name = "VirtualKeyboardTests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        var custom = ShortcutPreset(name: "Custom")
        custom.slots = Array(custom.slots.prefix(12))
        custom.slots[0] = Shortcut(command: .find)
        defaults.set(try JSONEncoder().encode(SavedPresets(presets: [custom], selectedID: custom.id)),
                     forKey: "virtualkeyboard.presets.v2")

        let migrated = ShortcutStore(defaults: defaults, logger: RecordingLogger())
        XCTAssertEqual(migrated.presets.count, 1)
        XCTAssertEqual(migrated.presets[0].slots.count, 16)
        XCTAssertEqual(migrated.presets[0].slots[0].command, .find)
        XCTAssertTrue(migrated.presets[0].slots.suffix(4).allSatisfy { $0.kind == .empty })
    }
    @MainActor func testLegacyDefaultBasicMigratesToNewFourByFourLayout() throws {
        let name = "VirtualKeyboardTests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        var legacy = ShortcutPreset(name: "基本操作", commands: [.copy, .paste, .undo, .selectAll, .tab, .delete,
                                                                  .backspace, .enter, .cursorLeft, .cursorDown,
                                                                  .cursorUp, .cursorRight])
        legacy.slots = Array(legacy.slots.prefix(12))
        defaults.set(try JSONEncoder().encode(SavedPresets(presets: [legacy], selectedID: legacy.id)),
                     forKey: "virtualkeyboard.presets.v2")

        let migrated = ShortcutStore(defaults: defaults, logger: RecordingLogger())
        XCTAssertEqual(migrated.presets[0].slots.map(\.command), ShortcutPreset.defaults[0].slots.map(\.command))
    }
    @MainActor func testTemplatesPersistMRUAndInsertWithoutAutomaticSend() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VirtualKeyboardTests.\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("templates.json")
        let templates = PhraseTemplateStore(fileURL: url, logger: RecordingLogger())
        XCTAssertEqual(templates.items.count, 10)
        XCTAssertTrue(templates.add(title: "追加", text: "追加本文"))
        let originalFirst = templates.items[0]
        let selected = templates.items[3]
        XCTAssertTrue(templates.markUsed(id: selected.id, at: Date(timeIntervalSince1970: 100)))
        XCTAssertEqual(templates.items[0].id, selected.id)
        XCTAssertEqual(PhraseTemplateStore(fileURL: url, logger: RecordingLogger()).items[0].id, selected.id)

        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        let model = KeyboardModel(session: session, shortcuts: store(), history: history(),
                                  templates: templates, logger: RecordingLogger())
        session.start(); model.text = "既存"
        model.insertTemplate(originalFirst)
        XCTAssertEqual(model.text, "既存\n追加本文")
        XCTAssertTrue(transport.sent.isEmpty)
        XCTAssertEqual(templates.items[0].id, originalFirst.id)
    }
    @MainActor func testTemplateLimitAndCorruptFileRecoveryDoNotLogText() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VirtualKeyboardTests.\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("templates.json")
        let templates = PhraseTemplateStore(fileURL: url, logger: RecordingLogger())
        for index in templates.items.count..<PhraseTemplateStore.maximumCount {
            XCTAssertTrue(templates.add(title: "T\(index)", text: "Body \(index)"))
        }
        XCTAssertFalse(templates.add(title: "overflow", text: "overflow"))
        XCTAssertEqual(templates.items.count, PhraseTemplateStore.maximumCount)

        try Data("PRIVATE TEMPLATE".utf8).write(to: url, options: .atomic)
        let logger = RecordingLogger()
        let recovered = PhraseTemplateStore(fileURL: url, logger: logger)
        XCTAssertEqual(recovered.items.count, 10)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("templates.corrupt").path))
        let logged = try JSONEncoder().encode(logger.events)
        XCTAssertFalse(String(decoding: logged, as: UTF8.self).contains("PRIVATE TEMPLATE"))
    }
    func testCtrlACombinationIsNormalizedAndSerializable() throws {
        var shortcut = Shortcut()
        shortcut.kind = .keyCombination
        shortcut.label = "Select All"
        shortcut.modifiers = [.ctrl]
        shortcut.key = KeyValidation.normalized("A")
        XCTAssertTrue(shortcut.isValid)
        let message = try XCTUnwrap(shortcut.message())
        XCTAssertEqual(message.type, .keyCombination)
        XCTAssertEqual(message.payload.modifiers, [.ctrl])
        XCTAssertEqual(message.payload.key, "a")
        XCTAssertEqual(try JSONDecoder().decode(OutgoingMessage.self, from: JSONEncoder().encode(message)), message)
    }
    func testTrackpadMessagesEncodeExpectedV2Payloads() throws {
        let messages = [OutgoingMessage.pointerMove(12, -8), .pointerScroll(0, 120), .pointerClick("right")]
        let objects = try messages.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) as! [String: Any] }
        XCTAssertEqual(objects.map { $0["type"] as? String }, ["pointer", "pointer", "pointer"])
        let move = objects[0]["payload"] as? [String: Any]
        XCTAssertEqual(move?["action"] as? String, "move"); XCTAssertEqual(move?["x"] as? Int, 12)
        XCTAssertEqual(move?["y"] as? Int, -8)
        let scroll = objects[1]["payload"] as? [String: Any]
        XCTAssertEqual(scroll?["action"] as? String, "scroll"); XCTAssertEqual(scroll?["y"] as? Int, 120)
        let click = objects[2]["payload"] as? [String: Any]
        XCTAssertEqual(click?["action"] as? String, "click"); XCTAssertEqual(click?["button"] as? String, "right")
        XCTAssertEqual(VersionInfo.sender().specificationVersion, "2.7")
        XCTAssertTrue(VersionInfo.sender().capabilities?.contains("trackpad") == true)
    }
    func testFramesMatchSharedPythonFixturesExactly() throws {
        struct Fixture: Decodable {
            let message: OutgoingMessage
            let frames: [String: [String]]
        }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/protocol.json")
        let fixtures = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: url))
        for fixture in fixtures {
            for (mtu, encoded) in fixture.frames {
                let frames = try ChunkCodec.frames(for: fixture.message, maximumSize: Int(mtu)!)
                XCTAssertEqual(frames, encoded.map { Data(base64Encoded: $0)! })
                XCTAssertTrue(frames.allSatisfy { $0.count <= Int(mtu)! })
            }
        }
    }
    func testChunkSizeLimitAndLongUnicode() throws {
        let message = OutgoingMessage.text(String(repeating: "こんにちは👋", count: 1000))
        let frames = try ChunkCodec.frames(for: message, maximumSize: 20)
        var data = Data()
        frames.forEach { data.append($0.dropFirst(ChunkCodec.headerSize)) }
        XCTAssertEqual(try JSONDecoder().decode(OutgoingMessage.self, from: data), message)
        XCTAssertThrowsError(try ChunkCodec.frames(for: .text(String(repeating: "x", count: ChunkCodec.maxMessageBytes)), maximumSize: 20))
        XCTAssertThrowsError(try ChunkCodec.frames(for: message, maximumSize: 14))
    }
    @MainActor func testHistoryPersistenceLimitDeletionAndRestoreUsesNewID() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VirtualKeyboardTests.\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.json")
        let store = SentTextHistoryStore(fileURL: url, logger: RecordingLogger())
        let ids = (0...SentTextHistoryStore.maximumCount).map { _ in UUID() }
        for (index, id) in ids.enumerated() { XCTAssertTrue(store.append(id: id, text: "text \(index)")) }
        XCTAssertEqual(store.items.count, SentTextHistoryStore.maximumCount)
        XCTAssertNil(store.items.first(where: { $0.id == ids[0] }))
        XCTAssertTrue(store.append(id: ids.last!, text: "duplicate"))
        XCTAssertEqual(store.items.count, SentTextHistoryStore.maximumCount)

        let restoredStore = SentTextHistoryStore(fileURL: url, logger: RecordingLogger())
        XCTAssertEqual(restoredStore.items, store.items)
        let selected = restoredStore.items[0]
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        let model = KeyboardModel(session: session, shortcuts: self.store(), history: restoredStore,
                                  logger: RecordingLogger())
        session.start(); model.restore(selected); model.sendText()
        XCTAssertEqual(model.text, selected.text)
        XCTAssertNotEqual(transport.sent[0].id, selected.id)
        XCTAssertTrue(restoredStore.delete(id: selected.id))
        XCTAssertFalse(restoredStore.items.contains(where: { $0.id == selected.id }))
        XCTAssertTrue(restoredStore.removeAll()); XCTAssertTrue(restoredStore.items.isEmpty)
    }
    @MainActor func testHistorySaveFailureDoesNotChangeSuccessfulSend() async {
        let history = SentTextHistoryStore(fileURL: URL(fileURLWithPath: "/dev/null/history.json"),
                                           logger: RecordingLogger())
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        let model = KeyboardModel(session: session, shortcuts: store(), history: history, logger: RecordingLogger())
        session.start(); model.text = "sent"; model.sendText(); transport.ack(transport.sent[0].id)
        XCTAssertEqual(model.text, "")
        XCTAssertTrue(history.items.isEmpty)
        XCTAssertEqual(model.notice, "PCへ送信しましたが、履歴を保存できませんでした")
    }
    @MainActor func testCorruptHistoryIsQuarantinedWithoutLoggingContents() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VirtualKeyboardTests.\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("history.json")
        try Data("PRIVATE HISTORY".utf8).write(to: url)
        let logger = RecordingLogger()
        let history = SentTextHistoryStore(fileURL: url, logger: logger)
        XCTAssertTrue(history.items.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("history.corrupt").path))
        let logged = try JSONEncoder().encode(logger.events)
        XCTAssertFalse(String(decoding: logged, as: UTF8.self).contains("PRIVATE HISTORY"))
        XCTAssertEqual(logger.events.first?.event_type, "history_read_failed")
    }
    func testSenderInfoUsesV2ChunkingAndContainsVersions() throws {
        let message = SenderInfoMessage(id: UUID(), payload: PeerVersionInfo(
            protocolVersion: 2, specificationVersion: "2.2", applicationVersion: "1.1",
            buildNumber: "2", platform: "iOS"))
        let frames = try ChunkCodec.frames(for: message, id: message.id, maximumSize: 20)
        XCTAssertGreaterThan(frames.count, 1)
        var data = Data(); frames.forEach { data.append($0.dropFirst(ChunkCodec.headerSize)) }
        let decoded = try JSONDecoder().decode(SenderInfoMessage.self, from: data)
        XCTAssertEqual(decoded.payload, message.payload)
    }
    @MainActor func testReceiverVersionPropagatesThroughSession() async {
        let transport = FakeTransport()
        let session = SessionManager(transport: transport, scheduler: FakeScheduler(), logger: RecordingLogger())
        let info = PeerVersionInfo(protocolVersion: 2, specificationVersion: "2.2",
                                   applicationVersion: "0.2.2", buildNumber: nil, platform: "macOS",
                                   capabilities: ["trackpad"])
        transport.onPeerVersion?(info)
        XCTAssertEqual(session.receiverVersion, info)
        XCTAssertTrue(session.supportsTrackpad)
    }

    @MainActor func testConfigurationBackupExportImportAndValidation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VirtualKeyboardTests.\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let name = "VirtualKeyboardTests.\(UUID())"
        let preferences = UserDefaults(suiteName: name)!
        defer { preferences.removePersistentDomain(forName: name) }

        let shortcuts = ShortcutStore(defaults: preferences, logger: RecordingLogger())
        let templates = PhraseTemplateStore(fileURL: directory.appendingPathComponent("templates.json"),
                                            logger: RecordingLogger(), preferences: preferences)
        let savedHistory = history()
        _ = savedHistory.append(id: UUID(), text: "PRIVATE SENT HISTORY")
        let draft = DraftStore(fileURL: directory.appendingPathComponent("draft.json"))
        let model = KeyboardModel(session: SessionManager(transport: FakeTransport()),
                                  shortcuts: shortcuts, history: savedHistory,
                                  templates: templates, logger: RecordingLogger(),
                                  draftStore: draft, preferences: preferences)
        model.text = "PRIVATE DRAFT TEXT"
        _ = shortcuts.save(ShortcutPreset(name: "カスタムページ", commands: [.copy, .paste]))
        _ = templates.add(title: "署名", text: "よろしくお願いいたします。")
        templates.keepsOrder = true
        model.savesHistory = false
        preferences.set(true, forKey: "largeShortcutButtons")
        preferences.set(false, forKey: "showTrackpadPage")
        preferences.set(1, forKey: "defaultStartPage")
        preferences.set(0.75, forKey: "shortcutVerticalPosition")

        let exported = ConfigurationBackup.export(model: model, preferences: preferences)
        XCTAssertTrue(exported.isValid)
        let jsonData = try exported.encodedJSON()
        let jsonString = String(decoding: jsonData, as: UTF8.self)
        XCTAssertFalse(jsonString.contains("PRIVATE SENT HISTORY"))
        XCTAssertFalse(jsonString.contains("PRIVATE DRAFT TEXT"))

        let targetName = "VirtualKeyboardTests.\(UUID())"
        let targetPreferences = UserDefaults(suiteName: targetName)!
        defer { targetPreferences.removePersistentDomain(forName: targetName) }
        let targetShortcuts = ShortcutStore(defaults: targetPreferences, logger: RecordingLogger())
        let targetTemplates = PhraseTemplateStore(fileURL: directory.appendingPathComponent("target-templates.json"),
                                                  logger: RecordingLogger(), preferences: targetPreferences)
        let targetModel = KeyboardModel(session: SessionManager(transport: FakeTransport()),
                                        shortcuts: targetShortcuts, history: history(),
                                        templates: targetTemplates, logger: RecordingLogger(),
                                        preferences: targetPreferences)

        let decoded = try ConfigurationBackup.decode(from: jsonData)
        XCTAssertTrue(decoded.apply(to: targetModel, preferences: targetPreferences))
        XCTAssertEqual(targetPreferences.double(forKey: "shortcutVerticalPosition"), 0.75)
        var legacyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: jsonData) as? [String: Any])
        legacyJSON.removeValue(forKey: "shortcutVerticalPosition")
        let legacy = try ConfigurationBackup.decode(from: JSONSerialization.data(withJSONObject: legacyJSON))
        XCTAssertTrue(legacy.apply(to: targetModel, preferences: targetPreferences))
        XCTAssertEqual(targetPreferences.double(forKey: "shortcutVerticalPosition"), 0)
        XCTAssertEqual(targetShortcuts.presets.map(\.name), shortcuts.presets.map(\.name))
        XCTAssertEqual(targetTemplates.items.map(\.title), templates.items.map(\.title))
        XCTAssertTrue(targetTemplates.keepsOrder)
        XCTAssertFalse(targetModel.savesHistory)
        XCTAssertTrue(targetPreferences.bool(forKey: "largeShortcutButtons"))
        XCTAssertFalse(targetPreferences.bool(forKey: "showTrackpadPage"))
        XCTAssertEqual(targetPreferences.integer(forKey: "defaultStartPage"), 1)

        XCTAssertThrowsError(try ConfigurationBackup.decode(from: Data("{}".utf8)))
    }
}
