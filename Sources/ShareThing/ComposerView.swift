import AppKit
import ShareThingCore
import SwiftUI

/// Where a message is written, or changed after it was sent.
struct ComposerView: View {
    let recipient: String
    @Binding var draft: Draft
    /// Typing goes to the message field when this becomes true.
    var wantsFocus = true
    let chooseFile: () -> Void
    let attach: ([URL]) -> Void
    let send: () -> Void
    /// Only when changing a message.
    var cancel: (() -> Void)?

    @State private var height = MessageField.minimumHeight

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !draft.attachments.isEmpty {
                ScrollView(.horizontal) {
                    HStack(alignment: .bottom, spacing: 12) {
                        ForEach(draft.attachments) { attachment in
                            FilePreviewView(
                                name: attachment.url.lastPathComponent, url: attachment.url,
                                maximumSize: CGSize(width: 160, height: 100))
                                .overlay(alignment: .topTrailing) { removeButton(for: attachment) }
                        }
                    }
                }
                .scrollIndicators(.never)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .bottom, spacing: 8) {
                SquareButton(symbol: "plus", label: "Share a file", action: chooseFile)
                MessageField(text: $draft.text, height: $height, wantsFocus: wantsFocus, submit: send, cancel: cancel, attach: attach)
                    .frame(height: height)
                    .overlay(alignment: .topLeading) {
                        if draft.text.isEmpty {
                            Text("Message \(recipient)")
                                .lineLimit(1)
                                .foregroundStyle(.ink.opacity(0.5))
                                .padding(.leading, MessageField.inset.width)
                                .frame(height: MessageField.minimumHeight)
                                .allowsHitTesting(false)
                        }
                    }
                    .border(.ink, width: Style.line)
                Button(cancel == nil ? "Send" : "Done", action: send)
                    .buttonStyle(BlackButtonStyle(filled: true))
                    .disabled(draft.isEmpty)
                if let cancel {
                    Button("Cancel", action: cancel)
                        .buttonStyle(BlackButtonStyle())
                        // Also when typing goes somewhere else.
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(cancel == nil ? 12 : 0)
    }

    private func removeButton(for attachment: Draft.Attachment) -> some View {
        Button {
            draft.attachments.removeAll { $0.id == attachment.id }
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.paper)
                .frame(width: 22, height: 22)
                .background(.ink)
                .clickableOutline()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(cancel == nil ? "Don't share" : "Delete") \(attachment.url.lastPathComponent)")
    }
}

/// A text field that grows with its text. Return sends; Shift-Return or Option-Return starts a new line.
/// Escape cancels, if there is something to cancel.
///
/// SwiftUI's own field would swallow files dropped on it, and insert their paths as text.
struct MessageField: NSViewRepresentable {
    static let minimumHeight: CGFloat = 32
    static let maximumHeight: CGFloat = 160
    static let inset = CGSize(width: 10, height: 7)

    @Binding var text: String
    @Binding var height: CGFloat
    let wantsFocus: Bool
    let submit: () -> Void
    let cancel: (() -> Void)?
    let attach: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let view = MessageTextView(usingTextLayoutManager: false)
        view.delegate = context.coordinator
        view.font = NSFont(name: "Lexend-Regular", size: 14) ?? .systemFont(ofSize: 14)
        view.textColor = Style.ink
        view.insertionPointColor = Style.ink
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        view.textContainerInset = Self.inset
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true
        view.autoresizingMask = .width
        view.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.setAccessibilityLabel("Message")

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let gainsFocus = wantsFocus && !context.coordinator.field.wantsFocus
        context.coordinator.field = self
        guard let view = scroll.documentView as? MessageTextView else { return }
        // Not during a view update.
        if gainsFocus { Task { view.window?.makeFirstResponder(view) } }
        view.attach = attach
        view.widthChanged = { [weak view, weak coordinator = context.coordinator] in
            if let view { coordinator?.measure(view) }
        }
        if view.string != text {
            view.string = text
            view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            context.coordinator.measure(view)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var field: MessageField
        init(_ field: MessageField) { self.field = field }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            field.text = view.string
            measure(view)
        }

        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.cancelOperation(_:)), let cancel = field.cancel {
                cancel()
                return true
            }
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                view.insertNewlineIgnoringFieldEditor(nil)
            } else {
                field.submit()
            }
            return true
        }

        func measure(_ view: NSTextView) {
            guard let container = view.textContainer, let layout = view.layoutManager else { return }
            // Before it has a size, every letter would get its own line.
            guard container.size.width > 0 else { return }
            layout.ensureLayout(for: container)
            let needed = layout.usedRect(for: container).height + 2 * MessageField.inset.height
            let height = min(max(needed.rounded(.up), MessageField.minimumHeight), MessageField.maximumHeight)
            // Not during a view update.
            if height != field.height { Task { field.height = height } }
        }
    }
}

final class MessageTextView: NSTextView {
    var attach: ([URL]) -> Void = { _ in }
    var widthChanged: () -> Void = {}

    override func setFrameSize(_ newSize: NSSize) {
        let width = frame.width
        super.setFrameSize(newSize)
        if frame.width != width { widthChanged() }
    }

    // Leave dropped files to the window.
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    /// Pasting files copied in Finder shares them.
    override func paste(_ sender: Any?) {
        let files = NSPasteboard.general.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if files.isEmpty { pasteAsPlainText(sender) } else { attach(files) }
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), NSPasteboard.general.availableType(from: [.fileURL]) != nil { return true }
        return super.validateUserInterfaceItem(item)
    }
}
