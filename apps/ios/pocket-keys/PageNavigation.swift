import SwiftUI

private struct PageDestination: Identifiable {
    let index: Int
    let title: String
    var id: Int { index }
}

@MainActor private func pageDestinations(_ model: KeyboardModel) -> [PageDestination] {
    [PageDestination(index: 1, title: "よく使うテンプレート"),
       PageDestination(index: 2, title: "テキスト入力")]
    + model.shortcuts.presets.enumerated().map { offset, preset in
        PageDestination(index: offset + 3, title: preset.name)
    }
}

struct PageControls: View {
    @ObservedObject var model: KeyboardModel
    @Binding var selectedPage: Int
    @Binding var showPagePicker: Bool
    @Binding var reachOffset: CGFloat
    @Binding var reachDragOrigin: CGFloat?
    let maxOffset: CGFloat
    let showTextPage: () -> Void
    @Environment(\.sizeCategory) private var sizeCategory

    var body: some View {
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
        let destinations = pageDestinations(model)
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

    private var pageName: String {
        if selectedPage == 0 { return "トラックパッド" }
        if selectedPage == 1 { return "よく使うテンプレート" }
        if selectedPage == 2 { return "テキスト入力" }
        let index = selectedPage - 3
        return model.shortcuts.presets.indices.contains(index) ? model.shortcuts.presets[index].name : "ショートカット"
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
}

struct PagePicker: View {
    @ObservedObject var model: KeyboardModel
    @Binding var selectedPage: Int
    @Binding var showPagePicker: Bool

    var body: some View {
        let destinations = pageDestinations(model)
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
}

struct PageTransitionButton: View {
    let delta: Int
    let label: String
    let symbol: String
    @ObservedObject var model: KeyboardModel
    @Binding var selectedPage: Int

    var body: some View {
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
}
