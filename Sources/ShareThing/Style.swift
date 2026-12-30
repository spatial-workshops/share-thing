import ShareThingCore
import SwiftUI

extension Font {
    static func lexend(_ size: CGFloat = 14) -> Font { .custom("Lexend-Regular", fixedSize: size) }
    static func lexendBold(_ size: CGFloat = 14) -> Font { .custom("Lexend-SemiBold", fixedSize: size) }
}

enum Style {
    static let line: CGFloat = 2
    /// #ff9900, behind text that matches the filter.
    static let highlight = Color(.sRGB, red: 1, green: 0.6, blue: 0)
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
        }
    }
}

/// A solid black line, horizontal by default.
struct Line: View {
    var body: some View {
        Rectangle().fill(.black).frame(height: Style.line)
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
            .foregroundStyle(inverted ? .white : .black)
            .background(inverted ? .black : .white)
            .border(.black, width: Style.line)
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
                .border(.black, width: Style.line)
                .accessibilityLabel(label)
        }
    }
}
