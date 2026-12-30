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
    /// Whether this is the first row of what was sent together.
    let isFirstPart: Bool
    /// The changes being made to this message.
    let edit: MessageEdit?
    /// Only one message can be edited at a time.
    let canEdit: Bool
}

struct RowActions {
    let retry: (UUID) -> Void
    let quickLook: (URL) -> Void
    /// These two take a `ChatMessage.messageID`.
    let edit: (UUID) -> Void
    let delete: (UUID) -> Void
    let finishEdit: () -> Void
    let cancelEdit: () -> Void
    let chooseFile: (MessageEdit) -> Void
}

struct MessageRow: View {
    let model: RowModel
    let actions: RowActions
    /// The list tells, because rows move under a pointer that stays where it is. SwiftUI's `onHover` also takes
    /// the text cursor away from text that can be selected.
    let isHovering: Bool

    private var message: ChatMessage { model.message }
    private var showsToolbar: Bool { isHovering && message.isMine && model.edit == nil }

    var body: some View {
        if model.edit != nil, !model.isFirstPart {
            // The editor in the first row has everything that was sent together.
            Color.clear.frame(height: 0)
        } else {
            row
        }
    }

    private var row: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let author = model.author {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(author).font(.lexendBold())
                    Text(time).font(.lexend(11)).foregroundStyle(.ink.opacity(0.6))
                    if showsToolbar { toolbar }
                }
                .padding(.top, 12)
            }
            if let edit = model.edit {
                MessageEditor(edit: edit, actions: actions)
            } else {
                content
            }
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topTrailing) {
            // Rows without a heading have no time to put it next to.
            if showsToolbar, model.author == nil {
                if case .file = message.body {
                    ViewThatFits(in: .horizontal) {
                        timeAndToolbar
                            .padding(.leading, FileCard.width + 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        // In a narrow window, over the corner of the file.
                        timeAndToolbar
                    }
                } else {
                    timeAndToolbar
                }
            }
        }
    }

    private var timeAndToolbar: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(time).font(.lexend(11)).foregroundStyle(.ink.opacity(0.6))
            toolbar
        }
        .fixedSize()
        .padding(.vertical, 4)
        .padding(.leading, 8)
        .background(.paper)
    }

    private var toolbar: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button("Edit") { actions.edit(message.messageID) }
                .disabled(!model.canEdit)
                .opacity(model.canEdit ? 1 : 0.5)
                .help(model.canEdit ? "" : "Finish the edit you started first")
                .accessibilityLabel("Edit message")
            Button("Delete") { actions.delete(message.messageID) }
                .accessibilityLabel("Delete message")
        }
        .buttonStyle(TextButtonStyle())
        .font(.lexend(11))
        .foregroundStyle(.ink.opacity(0.6))
    }

    @ViewBuilder private var content: some View {
        switch message.body {
        case .text(let text):
            let links = Links.find(in: text)
            Text(styled(text, links: links))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .overlay {
                    if !links.isEmpty { LinkCursor(text: text, links: links.map { NSRange($0.range, in: text) }) }
                }
        case .file(let info):
            FileCard(
                info: info, url: model.fileURL, progress: model.progress, query: model.query,
                quickLook: actions.quickLook)
        }
        if isMarkedEdited || deliveryNote != nil {
            HStack(spacing: 8) {
                if isMarkedEdited { Text("Edited").foregroundStyle(.ink.opacity(0.6)) }
                if let deliveryNote { deliveryNote }
                if message.isMine, case .failed = message.state {
                    Button("Try again") { actions.retry(message.id) }.buttonStyle(TextButtonStyle())
                }
            }
            .font(.lexend(11))
        }
    }

    private var isMarkedEdited: Bool { message.isEdited && model.isFirstPart }

    private var deliveryNote: Text? {
        switch message.state {
        case .failed(let reason):
            return Text(message.isMine ? "Not delivered. \(reason)" : "Not received. \(reason)")
        case .waiting where message.isMine && model.progress == nil:
            return Text(message.hasEarlierDelivery == true ? "Edit not delivered yet" : "Not delivered yet")
                .foregroundColor(.ink.opacity(0.6))
        case .waiting, .complete:
            return nil
        }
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

/// A message being edited, in its place in the conversation.
private struct MessageEditor: View {
    @ObservedObject var edit: MessageEdit
    let actions: RowActions

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ComposerView(
                recipient: edit.recipient, draft: $edit.draft, chooseFile: { actions.chooseFile(edit) },
                attach: { edit.attach($0) }, send: actions.finishEdit, cancel: actions.cancelEdit)
            if let problem = edit.problem { Text(problem).font(.lexend(11)) }
        }
        .disabled(edit.isSaving)
    }
}

/// A shared file: its preview, name, and size. Clicking it opens Quick Look.
private struct FileCard: View {
    static let width: CGFloat = 280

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
                    name: info.name, url: url, maximumSize: CGSize(width: Self.width, height: 200), isCached: true, query: query,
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
