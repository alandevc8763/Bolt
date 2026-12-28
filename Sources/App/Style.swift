import SwiftUI

/// Shared surfaces and controls, so that every page has the same depth, corners and feedback.
enum Style {
    static let corner: CGFloat = 10, smallCorner: CGFloat = 7
    static let hairline = UIColor.primary.opacity(0.09)
    static let panel = UIColor.primary.opacity(0.035)
    static func fill(hovering: Bool, selected: Bool = false) -> UIColor { .primary.opacity(selected ? 0.11 : hovering ? 0.07 : 0) }
    static let feedback = Animation.easeOut(duration: 0.12)

    static var accent: UIColor { UIColor(nsColor: Theme.accent) }
    /// Black or white, whichever reads better on the accent color.
    static var onAccent: UIColor {
        let a = Theme.current.accent
        return TerminalTheme.contrast(a, 0) >= TerminalTheme.contrast(a, 0xFFFFFF) ? .black.opacity(0.88) : .white
    }
}

/// The one main action of a page.
struct PrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Look(configuration: configuration) }
    private struct Look: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false
        var body: some View {
            configuration.label.fontWeight(.medium).foregroundStyle(Style.onAccent)
                .padding(.horizontal, 12).frame(height: 28)
                .background(Style.accent.gradient, in: RoundedRectangle(cornerRadius: Style.smallCorner))
                .brightness(configuration.isPressed ? -0.1 : hovering && enabled ? 0.05 : 0)
                .opacity(enabled ? 1 : 0.4).contentShape(Rectangle())
                .onHover { hovering = $0 }.animation(Style.feedback, value: hovering)
        }
    }
}

/// Everything else in a toolbar.
struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Look(configuration: configuration) }
    private struct Look: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false
        var body: some View {
            configuration.label.padding(.horizontal, 11).frame(height: 28)
                .background(.primary.opacity(configuration.isPressed ? 0.15 : hovering && enabled ? 0.1 : 0.05), in: RoundedRectangle(cornerRadius: Style.smallCorner))
                .overlay(RoundedRectangle(cornerRadius: Style.smallCorner).strokeBorder(Style.hairline))
                .opacity(enabled ? 1 : 0.4).contentShape(Rectangle())
                .onHover { hovering = $0 }.animation(Style.feedback, value: hovering)
        }
    }
}

/// A symbol without a frame of its own until the pointer is on it.
struct IconButton: ButtonStyle {
    var size: CGFloat = 28
    func makeBody(configuration: Configuration) -> some View { Look(configuration: configuration, size: size) }
    private struct Look: View {
        let configuration: Configuration, size: CGFloat
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false
        var body: some View {
            configuration.label.frame(width: size, height: size)
                .foregroundStyle(hovering && enabled ? .primary : .secondary)
                .background(.primary.opacity(configuration.isPressed ? 0.16 : hovering && enabled ? 0.09 : 0), in: RoundedRectangle(cornerRadius: Style.smallCorner))
                .opacity(enabled ? 1 : 0.4).contentShape(Rectangle())
                .onHover { hovering = $0 }.animation(Style.feedback, value: hovering)
        }
    }
}

/// Text that acts, in the accent color of the theme.
struct LinkButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Look(configuration: configuration) }
    private struct Look: View {
        let configuration: Configuration
        @State private var hovering = false
        var body: some View {
            configuration.label.foregroundStyle(Style.accent).underline(hovering)
                .opacity(configuration.isPressed ? 0.6 : 1).contentShape(Rectangle()).onHover { hovering = $0 }
        }
    }
}

/// A few choices side by side, of which one is shown.
struct Segments<Value: Hashable>: View {
    let values: [Value], label: (Value) -> String
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(values, id: \.self) { v in Segment(title: label(v), selected: v == selection) { selection = v } }
        }
        .padding(3).background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: Style.smallCorner + 2))
    }

    private struct Segment: View {
        let title: String, selected: Bool, action: () -> Void
        @State private var hovering = false
        var body: some View {
            Button(action: action) {
                Text(title).font(.callout).fontWeight(selected ? .medium : .regular).lineLimit(1).fixedSize()
                    .foregroundStyle(selected || hovering ? .primary : .secondary)
                    .padding(.horizontal, 5).frame(maxWidth: .infinity).frame(height: 24)
                    .background(.primary.opacity(selected ? 0.13 : 0), in: RoundedRectangle(cornerRadius: Style.smallCorner - 1))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { hovering = $0 }.animation(Style.feedback, value: hovering)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}

/// A row of a side panel list: no lines between rows, a soft background under the pointer.
private struct PanelRow: ViewModifier {
    @State private var hovering = false
    func body(content: Content) -> some View {
        content.padding(.horizontal, 10).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading)
            .background(Style.fill(hovering: hovering), in: RoundedRectangle(cornerRadius: Style.smallCorner))
            .contentShape(Rectangle()).onHover { hovering = $0 }.animation(Style.feedback, value: hovering)
            .listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
    }
}

extension View {
    func panelRow() -> some View { modifier(PanelRow()) }
}

/// The colored square that stands for a kind of connection.
struct IconTile: View {
    let symbol: String, color: UIColor
    var size: CGFloat = 36
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
        Image(systemName: symbol).font(.system(size: size * 0.44, weight: .medium)).foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.14)))
    }
}

/// What a page says when it has nothing to show.
struct EmptyState: View {
    let symbol: String, text: String
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 24, weight: .regular)).foregroundStyle(Style.accent)
                .frame(width: 60, height: 60).background(Style.accent.opacity(0.1), in: Circle()).accessibilityHidden(true)
            Text(text).multilineTextAlignment(.center).foregroundStyle(.secondary).lineSpacing(3)
        }.frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.vertical, 56)
    }
}
