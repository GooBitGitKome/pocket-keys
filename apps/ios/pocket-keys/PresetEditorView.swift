import SwiftUI

struct PresetSettingsView: View {
    @ObservedObject var model: KeyboardModel
    @AppStorage("largeShortcutButtons") private var largeShortcutButtons = false
    @AppStorage("shortcutVerticalPosition") private var shortcutVerticalPosition = 0.0
    @AppStorage("clearTextGestureEnabled") private var clearTextGestureEnabled = true
    @AppStorage("showTrackpadPage") private var showTrackpadPage = true
    @AppStorage("defaultStartPage") private var defaultStartPage = 2
    let onTextRequested: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationView {
            List {
                Section(header: Text("ショートカットのプリセット")) {
                    ForEach(model.shortcuts.presets) { preset in
                        NavigationLink(destination: PresetEditorView(preset: preset, store: model.shortcuts, closeSettings: { dismiss() })) {
                            Label(preset.name, systemImage: "square.grid.4x3.fill")
                                .padding(.vertical, 10)
                        }
                    }
                    if model.shortcuts.presets.count < 20 {
                        NavigationLink(destination: PresetEditorView(preset: ShortcutPreset(name: "新しいプリセット"), store: model.shortcuts, closeSettings: { dismiss() })) {
                            Label("プリセットを追加", systemImage: "plus.circle.fill").padding(.vertical, 10)
                        }
                    }
                }
                Section(header: Text("文章")) {
                    NavigationLink(destination: TemplateSettingsView(store: model.templates)) {
                        Label("よく使うテンプレート", systemImage: "text.badge.plus")
                    }
                    NavigationLink(destination: HistorySettingsView(model: model, closeSettings: {
                        onTextRequested(); dismiss()
                    })) {
                        Label("送信履歴", systemImage: "clock.arrow.circlepath")
                    }
                }
                Section(header: Text("操作と保存")) {
                    Toggle("ショートカットを大きく表示（2列）", isOn: $largeShortcutButtons)
                    VStack(alignment: .leading) {
                        Text("ショートカットの上下位置")
                        Slider(value: $shortcutVerticalPosition, in: 0...1)
                            .accessibilityLabel("ショートカットの上下位置")
                    }
                    Toggle("起動ページにトラックパッドを選択可能にする", isOn: $showTrackpadPage)
                    Picker("起動時のページ", selection: $defaultStartPage) {
                        if showTrackpadPage { Text("トラックパッド").tag(0) }
                        Text("よく使うテンプレート").tag(1)
                        Text("テキスト入力").tag(2)
                        Text("ショートカット").tag(3)
                    }
                    Toggle("下へのドラッグで文章を消去", isOn: $clearTextGestureEnabled)
                    Toggle("テンプレートの位置を固定", isOn: Binding(
                        get: { model.templates.keepsOrder }, set: { model.templates.keepsOrder = $0 }))
                    Toggle("送信した文章を履歴に保存", isOn: Binding(
                        get: { model.savesHistory }, set: { model.savesHistory = $0 }))
                    Text("入力中の下書きはこの端末に自動保存します。履歴保存をオフにしても、既存の履歴は残ります。削除は送信履歴から行えます。")
                        .font(.footnote).foregroundColor(PocketAppearance.secondary)
                }
                Section(header: Text("接続先の保護（PC固定）")) {
                    HStack {
                        Text("PC制限状態")
                        Spacer()
                        Text(model.session.trustedPeerID != nil ? "固定済み（登録PCのみ許可）" : "未固定（最初のPCを許可）")
                            .foregroundColor(PocketAppearance.secondary)
                    }
                    Button("現在接続中のPCを固定") {
                        _ = model.session.pinConnectedPeer()
                    }
                    .disabled(model.session.connectionState != .connected || model.session.connectedPeerID == nil)
                    if model.session.trustedPeerID != nil {
                        Button("PCの固定を解除", role: .destructive) {
                            model.session.revokeTrustedPeer()
                        }
                    }
                    Text("PCを固定すると、別のPCからのBluetooth接続や書き込みを拒否します。")
                        .font(.footnote).foregroundColor(PocketAppearance.secondary)
                }
                Section(header: Text("設定のバックアップと復元")) {
                    NavigationLink(destination: BackupSettingsView(model: model)) {
                        Label("プリセット・テンプレートのバックアップ", systemImage: "arrow.up.arrow.down.square")
                    }
                }
                Section(header: Text("入力について")) {
                    Text("日本語・英語・音声入力はiPhone標準キーボードで切り替えられます。文章を確認してから「PCへ送信」を押してください。")
                    Text("操作ログには送信時間・文字数・接続状態を記録します。入力した本文は記録しません。")
                }.font(.subheadline)
                Section(header: Text("バージョン情報")) {
                    let sender = VersionInfo.sender()
                    versionRow("Sender", sender.applicationVersion ?? "不明")
                    versionRow("ビルド", sender.buildNumber ?? "不明")
                    versionRow("仕様", VersionInfo.specificationVersion)
                    versionRow("通信プロトコル", String(VersionInfo.protocolVersion))
                    versionRow("Receiver", model.session.receiverVersion?.applicationVersion ?? "未取得")
                }.font(.subheadline)
            }
            .navigationTitle("設定")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("完了") { dismiss() } } }
        }.navigationViewStyle(.stack)
    }
    private func versionRow(_ label: String, _ value: String) -> some View {
        HStack { Text(label); Spacer(); Text(value).foregroundColor(PocketAppearance.secondary) }
    }
}

struct BackupSettingsView: View {
    @ObservedObject var model: KeyboardModel
    @State private var jsonText = ""
    @State private var statusMessage: String?

    var body: some View {
        Form {
            Section(header: Text("バックアップのエクスポート")) {
                Button("現在の設定をJSONとして書き出す") {
                    do {
                        let data = try ConfigurationBackup.export(model: model).encodedJSON()
                        jsonText = String(decoding: data, as: UTF8.self)
                        statusMessage = "設定JSONを生成しました。コピーして保存できます。"
                    } catch {
                        statusMessage = "設定JSONを生成できませんでした。"
                    }
                }
                Text("ショートカットプリセット・テンプレート・表示設定を含みます。送信履歴・下書き・評価データは含みません。")
                    .font(.footnote).foregroundColor(PocketAppearance.secondary)
            }
            Section(header: Text("バックアップJSON（編集・貼り付け）")) {
                TextEditor(text: $jsonText).frame(minHeight: 160).font(.system(.caption, design: .monospaced))
                Button("このJSONから設定を復元") {
                    guard let data = jsonText.data(using: .utf8),
                          let backup = try? ConfigurationBackup.decode(from: data),
                          backup.apply(to: model) else {
                        statusMessage = "JSONの形式または内容が正しくないため復元できませんでした。"
                        return
                    }
                    statusMessage = "プリセット・テンプレート・表示設定を復元しました。"
                }
                .disabled(jsonText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let statusMessage {
                Section {
                    Text(statusMessage).font(.footnote)
                }
            }
        }
        .navigationTitle("バックアップと復元")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct TemplateEditorTarget: Identifiable {
    let id = UUID()
    let item: PhraseTemplate?
}

struct TemplateSettingsView: View {
    @ObservedObject var store: PhraseTemplateStore
    @State private var editor: TemplateEditorTarget?
    @State private var showClearConfirmation = false

    var body: some View {
        List {
            Section {
                if store.items.isEmpty {
                    Text("テンプレートはありません").foregroundColor(PocketAppearance.secondary)
                }
                ForEach(store.items) { item in
                    HStack(spacing: 8) {
                        Button { editor = TemplateEditorTarget(item: item) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).font(.body.weight(.medium))
                                Text(item.text.replacingOccurrences(of: "\n", with: " "))
                                    .font(.caption).foregroundColor(PocketAppearance.secondary).lineLimit(2)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(PocketButtonStyle(kind: .row, padding: 0))
                        Button(role: .destructive) { _ = store.delete(id: item.id) } label: {
                            Image(systemName: "trash").frame(width: 44, height: 44)
                        }.accessibilityLabel("\(item.title)を削除")
                    }
                }
            } header: {
                Text("\(store.keepsOrder ? "固定順" : "MRU順")・\(store.items.count)/\(PhraseTemplateStore.maximumCount)件")
            } footer: {
                Text(store.keepsOrder ? "使用してもテンプレートの位置は変わりません。" : "使用したテンプレートが先頭へ移動します。テンプレート本文は操作ログへ記録しません。")
            }
            Section {
                if store.items.count < PhraseTemplateStore.maximumCount {
                    Button { editor = TemplateEditorTarget(item: nil) } label: {
                        Label("テンプレートを追加", systemImage: "plus.circle.fill")
                    }
                }
                if !store.items.isEmpty {
                    Button("すべて削除", role: .destructive) { showClearConfirmation = true }
                }
            }
        }
        .navigationTitle("テンプレート")
        .sheet(item: $editor) { target in TemplateEditorView(item: target.item, store: store) }
        .confirmationDialog("テンプレートをすべて削除しますか？", isPresented: $showClearConfirmation,
                            titleVisibility: .visible) {
            Button("すべて削除", role: .destructive) { _ = store.removeAll() }
            Button("キャンセル", role: .cancel) {}
        }
    }
}

struct TemplateEditorView: View {
    let item: PhraseTemplate?
    @ObservedObject var store: PhraseTemplateStore
    @State private var title: String
    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    init(item: PhraseTemplate?, store: PhraseTemplateStore) {
        self.item = item; self.store = store
        _title = State(initialValue: item?.title ?? "")
        _text = State(initialValue: item?.text ?? "")
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("表示名（24文字まで）")) { PocketTextField("例: ありがとう", text: $title) }
                Section(header: Text("本文（10,000文字まで）")) {
                    TextEditor(text: $text).frame(minHeight: 180)
                    Text("\(text.count)文字").font(.caption).foregroundColor(PocketAppearance.secondary)
                }
            }
            .navigationTitle(item == nil ? "テンプレートを追加" : "テンプレートを編集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") { save() }.disabled(!isValid)
                }
            }
        }.navigationViewStyle(.stack)
    }

    private var isValid: Bool {
        PhraseTemplate(title: title, text: text, createdAt: item?.createdAt ?? Date()).isValid
    }
    private func save() {
        let success: Bool
        if var item {
            item.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            item.text = text
            success = store.update(item)
        } else {
            success = store.add(title: title, text: text)
        }
        if success { dismiss() }
    }
}

struct HistorySettingsView: View {
    @ObservedObject var model: KeyboardModel
    let closeSettings: () -> Void
    @State private var pendingItem: SentTextHistoryItem?
    @State private var showClearConfirmation = false

    var body: some View {
        List {
            if model.history.items.isEmpty {
                Text("送信履歴はありません").foregroundColor(PocketAppearance.secondary)
            }
            ForEach(model.history.items) { item in
                HStack(spacing: 8) {
                    Button { select(item) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.sentAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundColor(PocketAppearance.secondary)
                            Text(item.text.replacingOccurrences(of: "\n", with: " ")).lineLimit(2)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(PocketButtonStyle(kind: .row, padding: 0)).disabled(model.isTextSending)
                    Button(role: .destructive) { _ = model.history.delete(id: item.id) } label: {
                        Image(systemName: "trash").frame(width: 44, height: 44)
                    }.disabled(model.isTextSending).accessibilityLabel("この履歴を削除")
                }
                .accessibilityElement(children: .contain)
            }
            if !model.history.items.isEmpty {
                Button("すべて削除", role: .destructive) { showClearConfirmation = true }
                    .disabled(model.isTextSending)
            }
        }
        .navigationTitle("送信履歴")
        .onAppear { model.historyOpened() }
        .alert(item: $pendingItem) { item in
            Alert(title: Text("入力中の文章を履歴の文章で置き換えますか？"),
                  primaryButton: .cancel(),
                  secondaryButton: .default(Text("置き換える")) { restore(item) })
        }
        .confirmationDialog("送信履歴をすべて削除しますか？", isPresented: $showClearConfirmation,
                            titleVisibility: .visible) {
            Button("すべて削除", role: .destructive) { _ = model.history.removeAll() }
            Button("キャンセル", role: .cancel) {}
        }
    }

    private func select(_ item: SentTextHistoryItem) {
        if model.text.isEmpty { restore(item) } else { pendingItem = item }
    }
    private func restore(_ item: SentTextHistoryItem) {
        model.restore(item)
        closeSettings()
    }
}

private struct SlotSelection: Identifiable { let id: Int }

struct PresetEditorView: View {
    let preset: ShortcutPreset
    @ObservedObject var store: ShortcutStore
    let closeSettings: () -> Void
    @State private var draft: ShortcutPreset
    @State private var selectedSlot: SlotSelection?
    @State private var showDiscard = false
    @Environment(\.dismiss) private var dismiss

    init(preset: ShortcutPreset, store: ShortcutStore, closeSettings: @escaping () -> Void) {
        self.preset = preset; self.store = store; self.closeSettings = closeSettings
        _draft = State(initialValue: preset)
    }
    var body: some View {
        Form {
            Section(header: Text("プリセット名（40文字まで）")) { PocketTextField("名前", text: $draft.name) }
            Section(header: Text("編集するボタンを選択")) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                    ForEach(draft.slots.indices, id: \.self) { index in
                        Button { selectedSlot = SlotSelection(id: index) } label: {
                            Text(draft.slots[index].kind == .empty ? "＋" : draft.slots[index].label)
                                .font(.subheadline).lineLimit(2).minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity, minHeight: 60)
                                .background(PocketAppearance.selection).cornerRadius(10)
                        }.buttonStyle(PocketButtonStyle(kind: .row, padding: 0))
                        .accessibilityLabel("スロット\(index + 1)、\(draft.slots[index].kind == .empty ? "未設定" : draft.slots[index].label)")
                    }
                }.padding(.vertical, 8)
            }
            if !draft.isValid { Text("名前と各ショートカットの設定を確認してください。").foregroundColor(PocketAppearance.onError) }
        }
        .navigationTitle("プリセット編集").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .interactiveDismissDisabled(draft != preset)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button("キャンセル") { if draft == preset { dismiss() } else { showDiscard = true } }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("保存") { if store.save(draft) { closeSettings() } }.disabled(!draft.isValid)
            }
        }
        .alert("変更内容を破棄しますか？", isPresented: $showDiscard) {
            Button("編集を続ける", role: .cancel) {}
            Button("破棄", role: .destructive) { dismiss() }
        }
        .sheet(item: $selectedSlot) { slot in
            ShortcutEditorView(shortcut: draft.slots[slot.id]) { draft.slots[slot.id] = $0 }
        }
    }
}

struct ShortcutEditorView: View {
    let shortcut: Shortcut
    let onSave: (Shortcut) -> Void
    @State private var draft: Shortcut
    @State private var showDiscard = false
    @Environment(\.dismiss) private var dismiss
    init(shortcut: Shortcut, onSave: @escaping (Shortcut) -> Void) {
        self.shortcut = shortcut; self.onSave = onSave; _draft = State(initialValue: shortcut)
    }
    var body: some View {
        NavigationView {
            Form {
                Picker("操作の種類", selection: $draft.kind) {
                    Text("基本コマンド").tag(ShortcutKind.command)
                    Text("キーの組み合わせ").tag(ShortcutKind.keyCombination)
                    Text("未設定").tag(ShortcutKind.empty)
                }
                if draft.kind != .empty {
                    PocketTextField("表示名（24文字まで）", text: $draft.label)
                    if draft.kind == .command {
                        Picker("コマンド", selection: $draft.command) {
                            ForEach(InputCommand.allCases) { Text($0.label).tag($0) }
                        }
                        Text("Copyなどの基本コマンドはPCのOSに合わせて変換されます。").font(.footnote)
                    } else {
                        Section(header: Text("修飾キー")) {
                            ForEach(KeyModifier.allCases) { modifier in
                                Toggle(modifier.label, isOn: Binding(
                                    get: { draft.modifiers.contains(modifier) },
                                    set: { enabled in
                                        draft.modifiers.removeAll { $0 == modifier }
                                        if enabled { draft.modifiers.append(modifier) }
                                    }))
                            }
                        }
                        Section(header: Text("通常キー")) {
                            PocketTextField("例: k、enter、f5", text: $draft.key)
                                .textInputAutocapitalization(.never).disableAutocorrection(true)
                            Text("半角英数・記号1文字、または tab / enter / backspace / delete / space / escape / left / right / up / down / home / end / pageUp / pageDown / f1〜f12")
                                .font(.footnote).foregroundColor(PocketAppearance.secondary)
                        }
                        Section(header: Text("組み合わせの確認")) {
                            Text(combinationPreview).foregroundColor(PocketAppearance.secondary)
                        }
                    }
                }
                if !draft.isValid { Text("表示名とキーの設定を確認してください。").foregroundColor(PocketAppearance.onError) }
            }
            .navigationTitle("ショートカット編集").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("キャンセル") { if draft == shortcut { dismiss() } else { showDiscard = true } }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") { save(); dismiss() }.disabled(!draft.isValid)
                }
            }
            .onChange(of: draft.command) { command in
                if draft.label.isEmpty || InputCommand.allCases.map(\.label).contains(draft.label) { draft.label = command.label }
            }
            .onChange(of: draft.kind) { kind in
                if kind == .command && draft.label.isEmpty { draft.label = draft.command.label }
            }
            .onChange(of: draft.key) { key in
                let normalized = KeyValidation.normalized(key)
                if normalized != key { draft.key = normalized }
            }
            .alert("変更内容を破棄しますか？", isPresented: $showDiscard) {
                Button("編集を続ける", role: .cancel) {}
                Button("破棄", role: .destructive) { dismiss() }
            }
        }.navigationViewStyle(.stack).interactiveDismissDisabled(draft != shortcut)
    }
    private var combinationPreview: String {
        let modifiers = KeyModifier.allCases.filter { draft.modifiers.contains($0) }.map(\.label)
        return (modifiers + [draft.key.isEmpty ? "キー未設定" : draft.key.uppercased()]).joined(separator: " + ")
    }
    private func save() {
        draft.label = draft.label.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.key = KeyValidation.normalized(draft.key)
        draft.modifiers = KeyModifier.allCases.filter { draft.modifiers.contains($0) }
        onSave(draft)
    }
}
