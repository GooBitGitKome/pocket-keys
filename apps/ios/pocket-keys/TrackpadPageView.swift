import SwiftUI

struct TrackpadPageView: View {
    @ObservedObject var model: KeyboardModel
    @Binding var scrollMode: Bool
    @Binding var trackpadSensitivity: Double
    let showTextPage: () -> Void

    private var trackpadReceiverCompatible: Bool {
        model.session.supportsTrackpad
            && model.session.receiverVersion?.capabilities?.contains("trackpad_unacked_v1") == true
    }

    var body: some View {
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
                DropActionsDialog(model: model).presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            } else {
                DropActionsDialog(model: model)
            }
        }
    }
}

private struct DropActionsDialog: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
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
}
