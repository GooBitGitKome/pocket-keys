import SwiftUI

/// Semantic sRGB pairs, with light/dark variants in the asset catalog.
/// Keep foreground and fill together; do not apply opacity to disabled content.
enum PocketAppearance {
    static let canvas = Color("PKCanvas")
    static let surface = Color("PKSurface")
    static let text = Color("PKText")
    static let secondary = Color("PKSecondary")
    static let control = Color("PKControl")
    static let border = Color("PKBorder")
    static let divider = Color("PKDivider")
    static let action = Color("PKAction")
    static let onAction = Color("PKOnAction")
    static let pressed = Color("PKPressed")
    static let selection = Color("PKSelection")
    static let onSelection = Color("PKOnSelection")
    static let marker = Color("PKMarker")
    static let focus = Color("PKFocus")
    static let disabled = Color("PKDisabled")
    static let onDisabled = Color("PKOnDisabled")
    static let secondaryAction = Color("PKSecondaryAction")
    static let success = Color("PKSuccess")
    static let onSuccess = Color("PKOnSuccess")
    static let warning = Color("PKWarning")
    static let onWarning = Color("PKOnWarning")
    static let error = Color("PKError")
    static let onError = Color("PKOnError")
}

/// Use the same readable secondary color for empty fields as for other guidance.
/// The original title remains the native accessibility label.
struct PocketTextField: View {
    let title: LocalizedStringKey
    @Binding var text: String

    init(_ title: LocalizedStringKey, text: Binding<String>) {
        self.title = title
        _text = text
    }

    var body: some View {
        TextField(title, text: $text, prompt: Text(title).foregroundColor(PocketAppearance.secondary))
            .foregroundColor(PocketAppearance.text)
    }
}

struct PocketButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, row }
    var kind: Kind = .secondary
    var selected = false
    var busy = false
    var padding: CGFloat = 10
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        let pair = colors(pressed: configuration.isPressed, destructive: configuration.role == .destructive)
        configuration.label
            .padding(padding)
            .frame(minHeight: 44)
            .foregroundColor(pair.foreground)
            .background(pair.fill, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(border, lineWidth: selected ? 2 : 1))
            .overlay(RoundedRectangle(cornerRadius: 15)
                .stroke(focused ? PocketAppearance.focus : .clear, lineWidth: 3).padding(-4))
    }

    private var border: Color {
        if selected { return PocketAppearance.marker }
        if kind == .primary && enabled { return .clear }
        if kind == .row && enabled && !busy { return .clear }
        return PocketAppearance.border
    }

    private func colors(pressed: Bool, destructive: Bool) -> (fill: Color, foreground: Color) {
        if busy { return (PocketAppearance.selection, PocketAppearance.onSelection) }
        if !enabled { return (PocketAppearance.disabled, PocketAppearance.onDisabled) }
        if destructive { return (PocketAppearance.error, PocketAppearance.onError) }
        if selected { return (PocketAppearance.selection, PocketAppearance.onSelection) }
        if kind == .primary {
            return (pressed ? PocketAppearance.pressed : PocketAppearance.action, PocketAppearance.onAction)
        }
        return (pressed ? PocketAppearance.secondaryAction : (kind == .row ? .clear : PocketAppearance.control),
                PocketAppearance.text)
    }
}

extension View {
    func pocketAppearance() -> some View {
        foregroundColor(PocketAppearance.text)
            .tint(PocketAppearance.action)
            .accentColor(PocketAppearance.action)
            .buttonStyle(PocketButtonStyle())
    }
}
