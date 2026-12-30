import ShareThingCore
import SwiftUI

/// Narrows the conversation to messages that contain some text or are of some kinds.
struct FilterBar: View {
    @Binding var filter: MessageFilter
    /// Nil while nothing is filtered.
    let matchCount: Int?
    let hide: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("", text: $filter.text, prompt: Text("Filter messages and file names").foregroundColor(.gray))
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .border(.black, width: Style.line)
                    .accessibilityLabel("Filter messages and file names")
                    .focused($isFocused)
                    // Escape clears the filter, and then hides the bar.
                    .onExitCommand { if filter == MessageFilter() { hide() } else { clear() } }
                if filter.isTextTooShort {
                    Text("Type \(MessageFilter.minimumTextLength) or more characters")
                        .font(.lexend(12))
                        .foregroundStyle(.black.opacity(0.6))
                        .fixedSize()
                } else if let matchCount {
                    Text(matchCount == 1 ? "1 match" : "\(matchCount.formatted()) matches")
                        .font(.lexend(12))
                        .monospacedDigit()
                        .fixedSize()
                }
                SquareButton(symbol: "xmark", label: "Clear the filter", action: clear)
                    .disabled(filter == MessageFilter())
            }
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(ContentKind.allCases, id: \.self) { kind in
                        KindButton(kind: kind, isOn: filter.kinds.contains(kind)) {
                            filter.kinds.formSymmetricDifference([kind])
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .onAppear { isFocused = true }
    }

    private func clear() { filter = MessageFilter() }
}

private struct KindButton: View {
    let kind: ContentKind
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Text(kind.label)
                .font(.lexend(11))
                .fixedSize()
                .padding(.horizontal, 5)
                .frame(height: 24)
                .foregroundStyle(isOn ? .white : .black)
                .background(isOn ? .black : .white)
                .border(.black, width: Style.line)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(kind.explanation)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

extension ContentKind {
    var label: String {
        switch self {
        case .noAttachment: "No attachments"
        case .image: "Images"
        case .gif: "GIFs"
        case .movie: "Movies"
        case .audio: "Audio"
        case .pdf: "PDFs"
        case .document: "Documents"
        case .code: "Code"
        case .markdown: "Markdown"
        case .plaintext: "Plaintext"
        case .link: "URLs"
        case .archive: "Archives"
        case .binary: "Binary"
        }
    }

    var explanation: String {
        switch self {
        case .noAttachment: "Messages without a file"
        case .image: "Pictures, including GIFs"
        case .gif: "GIF files"
        case .movie: "Video files"
        case .audio: "Music and recordings"
        case .pdf: "PDF files"
        case .document: "Word processing, spreadsheets, presentations, and books"
        case .code: "Source code, scripts, web pages, and data such as JSON"
        case .markdown: "Markdown files"
        case .plaintext: "Text files that are not code or Markdown"
        case .link: "Messages with a web address"
        case .archive: "Zip files, disk images, and installers"
        case .binary: "Every other file"
        }
    }
}
