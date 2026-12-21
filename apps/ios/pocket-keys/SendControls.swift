import SwiftUI

struct SendControls: View {
    @ObservedObject var model: KeyboardModel
    @Binding var selectedPage: Int

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                PageTransitionButton(delta: -1, label: "前のページ", symbol: "chevron.left",
                                     model: model, selectedPage: $selectedPage)
                sendButton
                PageTransitionButton(delta: 1, label: "次のページ", symbol: "chevron.right",
                                     model: model, selectedPage: $selectedPage)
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

    private var sendUnavailableReason: String {
        if model.experimentInputBlocked { return "評価画面の案内を確認してください。" }
        if model.session.connectionState != .connected { return "PCに接続すると送信できます。" }
        return "文章を入力すると送信できます。"
    }
}

extension ConnectionState {
    var statusColor: Color {
        switch self {
        case .connected: return PocketAppearance.onSuccess
        case .connecting, .reconnecting: return PocketAppearance.secondary
        case .disconnected: return PocketAppearance.secondary
        }
    }

    var statusSymbol: String {
        switch self {
        case .connected: return "checkmark.circle"
        case .connecting, .reconnecting: return "arrow.triangle.2.circlepath"
        case .disconnected: return "circle.slash"
        }
    }
}
