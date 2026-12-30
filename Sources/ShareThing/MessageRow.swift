import AppKit
import ShareThingCore
import SwiftUI

/// Everything that a row shows. Rows are drawn again only when this changes.
struct RowModel: Equatable {
    let message: ChatMessage
    /// Nil if the row belongs to the group above it.
    let author: String?
    /// Nil until the file has arrived.
    let fileURL: URL?
    let progress: Double?
    /// Text to highlight.
    let query: String
}

struct RowActions {
    let retry: (UUID) -> Void
    let quickLook: (URL) -> Void
}

struct MessageRow: View {
    let model: RowModel
    let actions: RowActions

    private var message: ChatMessage { model.message }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let author = model.author {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(author).font(.lexendBold())
                    Text(time).font(.lexend(11)).foregroundStyle(.ink.opacity(0.6))
                }
                .padding(.top, 12)
            }
            switch message.body {
            case .text(let text):
                let links = Links.find(in: text)
                Text(styled(text, links: links))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .overlay {
                        if !links.isEmpty { LinkCursor(text: text, links: links.map { NSRange($0.range, in: text) }) }
                    }
                    .modifier(LinkTest())
            case .file(let info):
                FileCard(
                    info: info, url: model.fileURL, progress: model.progress, query: model.query,
                    quickLook: actions.quickLook)
            }
            if case .failed(let reason) = message.state {
                HStack(spacing: 8) {
                    Text(message.isMine ? "Not delivered. \(reason)" : "Not received. \(reason)")
                    if message.isMine {
                        Button("Try again") { actions.retry(message.id) }.buttonStyle(TextButtonStyle())
                    }
                }
                .font(.lexend(11))
            } else if message.isMine, message.state == .waiting, model.progress == nil {
                Text("Not delivered yet").font(.lexend(11)).foregroundStyle(.ink.opacity(0.6))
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

    /// Highlights matches, and makes web and email addresses clickable.
    private func styled(_ text: String, links: [(range: Range<String.Index>, url: URL)]) -> AttributedString {
        var result = AttributedString(text)
        for (range, url) in links {
            guard let linked = Range(range, in: result) else { continue }
            result[linked].link = url
            result[linked].foregroundColor = Color.ink
            result[linked].underlineStyle = .single
        }
        result.highlight(model.query, in: text)
        return result
    }
}

/// A shared file: its preview, name, and size. Clicking it opens Quick Look.
private struct FileCard: View {
    let info: FileInfo
    /// Nil until the file has arrived.
    let url: URL?
    let progress: Double?
    let query: String
    let quickLook: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if let url { quickLook(url) }
            } label: {
                FilePreviewView(
                    name: info.name, url: url, maximumSize: CGSize(width: 280, height: 200), isCached: true, query: query,
                    isClickable: true)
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
                Text(info.size.formatted(.byteCount(style: .file))).foregroundStyle(.ink.opacity(0.6))
                if let progress {
                    ProgressBar(value: progress).frame(width: 120)
                } else if let url {
                    Button("Save As…") { save(url) }.buttonStyle(TextButtonStyle())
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
            Rectangle().fill(.ink).frame(width: geometry.size.width * min(max(value, 0), 1))
        }
        .frame(height: 8)
        .border(.ink, width: Style.line)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue(value.formatted(.percent.precision(.fractionLength(0))))
    }
}
