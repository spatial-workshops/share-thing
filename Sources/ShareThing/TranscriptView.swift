import AppKit
import QuickLook
import ShareThingCore
import SwiftUI

struct TranscriptView: View {
    let node: ShareNode
    let contact: Contact
    @State private var quickLook: URL?
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var followsBottom = true

    private struct Extent: Equatable {
        let content, visible, bottom: CGFloat
        var isAtBottom: Bool { bottom >= content - 20 }
    }

    var body: some View {
        let messages = node.messages(with: contact.id)
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        MessageRow(
                            node: node, contact: contact, message: message,
                            showsAuthor: startsGroup(at: index, in: messages), quickLook: $quickLook)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            .scrollPosition($position)
            .onScrollGeometryChange(for: Extent.self) {
                Extent(content: $0.contentSize.height, visible: $0.containerSize.height, bottom: $0.visibleRect.maxY)
            } action: { old, new in
                followBottom(from: old, to: new)
            }
            .onChange(of: messages.last?.id) {
                if messages.last?.isMine == true {
                    followsBottom = true
                    position.scrollTo(edge: .bottom)
                }
            }
            if let explanation = node.status(of: contact.id).explanation(for: contact.name) {
                Text(explanation)
                    .font(.lexend(12))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
            }
        }
        .quickLookPreview($quickLook)
    }

    /// Stays at the newest message while messages arrive and previews load, until the user scrolls up.
    private func followBottom(from old: Extent, to new: Extent) {
        if new.isAtBottom {
            followsBottom = true
        } else if new.content == old.content, new.visible == old.visible, new.bottom < old.bottom {
            followsBottom = false
        } else if followsBottom {
            position.scrollTo(edge: .bottom)
        }
    }

    /// Messages in a row from the same person share one heading, unless they are five minutes apart.
    private func startsGroup(at index: Int, in messages: [ChatMessage]) -> Bool {
        guard index > 0 else { return true }
        let (previous, message) = (messages[index - 1], messages[index])
        return previous.isMine != message.isMine || message.sentAt.timeIntervalSince(previous.sentAt) > 300
    }
}

private struct MessageRow: View {
    let node: ShareNode
    let contact: Contact
    let message: ChatMessage
    let showsAuthor: Bool
    @Binding var quickLook: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if showsAuthor {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(message.isMine ? node.displayName : contact.name).font(.lexendBold())
                    Text(time).font(.lexend(11)).foregroundStyle(.black.opacity(0.6))
                }
                .padding(.top, 12)
            }
            switch message.body {
            case .text(let text):
                Text(Self.linked(text))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            case .file(let info):
                FileCard(
                    info: info, url: node.fileURL(of: message, with: contact.id),
                    progress: node.progress(of: message.id), quickLook: $quickLook)
            }
            if case .failed(let reason) = message.state {
                HStack(spacing: 8) {
                    Text(message.isMine ? "Not delivered. \(reason)" : "Not received. \(reason)")
                    if message.isMine {
                        Button("Try again") { node.retry(message.id, with: contact.id) }.underline().buttonStyle(.plain)
                    }
                }
                .font(.lexend(11))
            } else if message.isMine, message.state == .waiting, node.progress(of: message.id) == nil {
                Text("Not delivered yet").font(.lexend(11)).foregroundStyle(.black.opacity(0.6))
            }
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var time: String {
        Calendar.current.isDateInToday(message.sentAt)
            ? message.sentAt.formatted(date: .omitted, time: .shortened)
            : message.sentAt.formatted(date: .abbreviated, time: .shortened)
    }

    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Makes web and email addresses clickable.
    private static func linked(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        let matches = linkDetector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
        for match in matches {
            guard let url = match.url, ["http", "https", "mailto"].contains(url.scheme?.lowercased()),
                  let range = Range(match.range, in: text), let linked = Range(range, in: result) else { continue }
            result[linked].link = url
            result[linked].foregroundColor = .black
            result[linked].underlineStyle = .single
        }
        return result
    }
}

/// A shared file: its preview, name, and size. Clicking it opens Quick Look.
private struct FileCard: View {
    let info: FileInfo
    /// Nil until the file has arrived.
    let url: URL?
    let progress: Double?
    @Binding var quickLook: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                quickLook = url
            } label: {
                FilePreviewView(name: info.name, url: url, maximumSize: CGSize(width: 280, height: 200))
            }
            .buttonStyle(.plain)
            .disabled(url == nil)
            .modifier(FileDrag(url: url))
            .contextMenu {
                if let url {
                    Button("Open") { NSWorkspace.shared.open(url) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    Button("Save As…") { save(url) }
                }
            }
            HStack(spacing: 8) {
                Text(info.size.formatted(.byteCount(style: .file))).foregroundStyle(.black.opacity(0.6))
                if let progress {
                    ProgressBar(value: progress).frame(width: 120)
                } else if let url {
                    Button("Save As…") { save(url) }.underline().buttonStyle(.plain)
                }
            }
            .font(.lexend(11))
        }
    }

    private func save(_ url: URL) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        panel.directoryURL = .downloadsDirectory
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            // The panel has already asked about replacing an existing file.
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.trashItem(at: destination, resultingItemURL: nil)
            }
            try FileManager.default.copyItem(at: url, to: destination)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

private struct FileDrag: ViewModifier {
    let url: URL?

    func body(content: Content) -> some View {
        if let url {
            content.onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        } else {
            content
        }
    }
}

private struct ProgressBar: View {
    let value: Double

    var body: some View {
        GeometryReader { geometry in
            Rectangle().fill(.black).frame(width: geometry.size.width * min(max(value, 0), 1))
        }
        .frame(height: 8)
        .border(.black, width: Style.line)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue(value.formatted(.percent.precision(.fractionLength(0))))
    }
}
