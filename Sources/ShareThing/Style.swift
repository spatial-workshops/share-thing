import AppKit
import ShareThingCore
import SwiftUI

extension Font {
    static func lexend(_ size: CGFloat = 14) -> Font { .custom("Lexend-Regular", fixedSize: size) }
    static func lexendBold(_ size: CGFloat = 14) -> Font { .custom("Lexend-SemiBold", fixedSize: size) }
}

enum Style {
    static let line: CGFloat = 2
    /// #ff9900, behind text that matches the filter, and around what a click would act on.
    static let highlight = Color(.sRGB, red: 1, green: 0.6, blue: 0)
    /// Text and lines: black, or white in dark mode.
    static let ink = adaptive(light: .black, dark: .white)
    /// What is behind them: white, or black in dark mode.
    static let paper = adaptive(light: .white, dark: .black)

    private static func adaptive(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }
}

extension ShapeStyle where Self == Color {
    static var ink: Color { Color(nsColor: Style.ink) }
    static var paper: Color { Color(nsColor: Style.paper) }
}

extension String {
    /// The text with every match of `query` highlighted.
    func highlighting(_ query: String) -> AttributedString {
        var result = AttributedString(self)
        result.highlight(query, in: self)
        return result
    }
}

extension AttributedString {
    /// - Parameter text: The same text as a string.
    mutating func highlight(_ query: String, in text: String) {
        for match in MessageFilter.ranges(of: query, in: text) {
            guard let range = Range(match, in: self) else { continue }
            self[range].backgroundColor = Style.highlight
            // Readable on the highlight in dark mode too.
            self[range].foregroundColor = Color.black
        }
    }
}

/// A solid horizontal line.
struct Line: View {
    var body: some View {
        Rectangle().fill(.ink).frame(height: Style.line)
    }
}

/// Follows the pointer over something clickable: shows the pointing hand, and tells `isHovering`.
/// Does nothing while the view is disabled.
private struct Clickable: ViewModifier {
    @Binding var isHovering: Bool
    let isActive: Bool
    @Environment(\.isEnabled) private var isEnabled

    private var isClickable: Bool { isActive && isEnabled }

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content
                .onHover {
                    isHovering = $0
                    // Each message has a hosting view of its own. When the pointer jumps from one to something
                    // outside it, SwiftUI doesn't take the pointing hand back.
                    if !$0, isClickable { NSCursor.arrow.set() }
                }
                .pointerStyle(isClickable ? .link : .default)
        } else {
            content
                .onContinuousHover { phase in
                    switch phase {
                    case .active:
                        isHovering = true
                        // Again on every move, because other views can change it back.
                        if isClickable { NSCursor.pointingHand.set() }
                    case .ended:
                        isHovering = false
                        if isClickable { NSCursor.arrow.set() }
                    }
                }
                .onDisappear { if isHovering { NSCursor.arrow.set() } }
        }
    }
}

private struct ClickableOutline: ViewModifier {
    let isActive: Bool
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .border(isHovering && isActive && isEnabled ? Style.highlight : .ink, width: Style.line)
            .modifier(Clickable(isHovering: $isHovering, isActive: isActive))
    }
}

extension View {
    /// An outline that lights up under the pointer, unless the view is disabled or `isActive` is false.
    func clickableOutline(isActive: Bool = true) -> some View { modifier(ClickableOutline(isActive: isActive)) }
}

/// Underlined text. The line lights up under the pointer.
struct TextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Underlined(configuration: configuration)
    }

    private struct Underlined: View {
        let configuration: Configuration
        @State private var isHovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .underline(true, color: isHovering && isEnabled ? Style.highlight : .ink)
                .opacity(configuration.isPressed ? 0.5 : 1)
                .contentShape(Rectangle())
                .modifier(Clickable(isHovering: $isHovering, isActive: true))
        }
    }
}

struct BlackButtonStyle: ButtonStyle {
    var filled = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let inverted = filled != configuration.isPressed
        configuration.label
            .font(.lexend())
            .padding(.horizontal, 14)
            .frame(height: 32)
            .foregroundStyle(inverted ? .paper : .ink)
            .background(inverted ? .ink : .paper)
            .clickableOutline()
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.3)
    }
}

/// The square + buttons.
struct SquareButton: View {
    let symbol: String
    let label: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .bold)).frame(width: 4)
        }
        .buttonStyle(BlackButtonStyle(filled: isOn))
        .help(label)
        .accessibilityLabel(label)
    }
}

struct LabeledField: View {
    let label: String
    var prompt = ""
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.lexendBold(12))
            TextField("", text: $text, prompt: Text(prompt).foregroundColor(.gray))
                .textFieldStyle(.plain)
                .padding(8)
                .border(.ink, width: Style.line)
                .accessibilityLabel(label)
        }
    }
}
