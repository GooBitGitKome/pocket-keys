import SwiftUI

/// PIN entry shown when the PC starts pairing. The PIN is never sent; it only feeds CPace on this device.
struct PairingPINSheet: View {
    @ObservedObject var pairing: PairingController
    let request: PairingController.PINRequest
    @State private var pin = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationView {
            Form {
                Section(footer: Text("PCのPocketKeys Receiverに表示された6桁の数字を入力します。PINはBluetoothで送信されません。")) {
                    TextField("6桁のPIN", text: $pin)
                        .keyboardType(.numberPad)
                        .font(.system(.title, design: .monospaced))
                        .focused($focused)
                        .onChange(of: pin) { value in
                            let digits = String(value.filter { $0.isASCII && $0.isNumber }.prefix(Pairing.pinDigits))
                            if digits != value { pin = digits }
                        }
                        .accessibilityLabel("PCに表示された6桁のPIN")
                        .accessibilityHint("数字を6桁入力してから、ペアリングを押してください")
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let remaining = max(0, Int(request.expiresAt.timeIntervalSince(context.date)))
                        Text(remaining > 0 ? "有効期限まで \(remaining / 60)分\(String(format: "%02d", remaining % 60))秒"
                                           : "有効期限が切れました。PCで新しいPINを表示してください")
                            .font(.subheadline).foregroundColor(PocketAppearance.secondary)
                            .accessibilityLabel(remaining > 0 ? "有効期限まで約\(max(1, (remaining + 59) / 60))分"
                                                              : "有効期限が切れました")
                    }
                }
            }
            .navigationTitle("PCとペアリング")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { pairing.cancelPIN() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("ペアリング") { submit() }
                        .disabled(!Pairing.isValidPIN(pin))
                }
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled()
        .onAppear { focused = true }
        .onDisappear { pin = "" }
    }

    private func submit() {
        let entered = pin
        pin = ""
        pairing.submit(pin: entered)
    }
}

/// Registration status and removal in Settings.
struct PairingSettingsSection: View {
    @ObservedObject var pairing: PairingController
    @State private var confirmsRemoval = false

    var body: some View {
        Section(header: Text("PCとのペアリング"),
                footer: Text("登録したPC 1台とだけ、暗号化して通信します。別のPCを使うには登録を削除してから、PCでペアリングを開始してください。")) {
            HStack {
                Text("登録状態")
                Spacer()
                Text(statusLabel).foregroundColor(PocketAppearance.secondary)
            }
            .accessibilityElement(children: .combine)
            if pairing.status != .none {
                Button("登録を削除", role: .destructive) { confirmsRemoval = true }
                    .confirmationDialog("PCの登録を削除しますか？", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                        Button("登録を削除", role: .destructive) { pairing.removeRegistration() }
                        Button("キャンセル", role: .cancel) {}
                    } message: {
                        Text("接続中の場合はPCにも解除を通知します。再び使うにはペアリングが必要です。")
                    }
            }
        }
    }

    private var statusLabel: String {
        switch pairing.status {
        case .none: return "未登録"
        case .provisional: return "登録処理中"
        case .registered: return "登録済み"
        case .unavailable: return "読み込めません"
        }
    }
}
