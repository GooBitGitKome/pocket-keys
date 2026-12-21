import SwiftUI

struct TemplatePageView: View {
    @ObservedObject var model: KeyboardModel
    @Binding var selectedRange: NSRange
    @Binding var selectionHead: Int
    @Binding var selectionAnchor: Int
    @Binding var shiftSelection: Bool
    let showTextPage: () -> Void
    @Environment(\.sizeCategory) private var sizeCategory

    private var templateColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 10), count: sizeCategory.isAccessibilityCategory ? 1 : 2)
    }

    var body: some View {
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
}
