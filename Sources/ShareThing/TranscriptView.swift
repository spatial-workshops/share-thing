import AppKit
import QuickLook
import ShareThingCore
import SwiftUI

/// The messages that a filter found.
struct SearchResults {
    let filter: MessageFilter
    let messages: [ChatMessage]
    /// The conversation's version when it was searched.
    let version: Int
    /// Positions in `messages`.
    let matches: [Int]
}

/// A conversation, or the part of it that matches a filter.
struct TranscriptView: View {
    @ObservedObject var node: ShareNode
    let contact: Contact
    /// Nil to show everything.
    let results: SearchResults?
    @Binding var isFilterBarShown: Bool
    @Binding var edit: MessageEdit?
    let chooseFile: (MessageEdit?) -> Void

    @StateObject private var position = TranscriptPosition()
    @State private var quickLook: URL?
    /// The message to delete, once the user confirms it.
    @State private var deletion: UUID?

    var body: some View {
        VStack(spacing: 0) {
            MessageList(
                source: source, position: position,
                lastSent: node.messages(with: contact.id).last { $0.isMine }?.sentAt,
                actions: actions)
                .overlay {
                    if let results, results.matches.isEmpty {
                        Text("No messages match this filter.").foregroundStyle(.ink.opacity(0.6))
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    HStack(spacing: 8) {
                        if position.isFarFromEnd {
                            Button { position.scrollToEnd() } label: { Label("Latest", systemImage: "arrow.down") }
                                .buttonStyle(BlackButtonStyle(filled: true))
                                .help("Go to the newest message")
                        }
                        SquareButton(
                            symbol: "line.3.horizontal.decrease",
                            label: isFilterBarShown ? "Hide the filter bar" : "Filter messages", isOn: isFilterBarShown
                        ) { isFilterBarShown.toggle() }
                    }
                    .padding(12)
                    .padding(.trailing, scrollerWidth)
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
        .alert(
            "Delete this message?", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
            presenting: deletion
        ) { message in
            Button("Delete Message", role: .destructive) { node.deleteMessage(message, with: contact.id) }
            Button("Cancel", role: .cancel) {}
        } message: { message in
            Text(explanation(ofDeleting: message))
        }
    }

    private var actions: RowActions {
        RowActions(
            retry: { [node, contact] in node.retry($0, with: contact.id) },
            quickLook: { quickLook = $0 },
            edit: { [node, contact] in
                if edit == nil { edit = MessageEdit(message: $0, with: contact, in: node) }
            },
            delete: { deletion = $0 },
            finishEdit: { [node] in
                guard let current = edit else { return }
                Task {
                    if await current.save(in: node), edit == current { edit = nil }
                }
            },
            cancelEdit: { if edit?.isSaving == false { edit = nil } },
            chooseFile: chooseFile)
    }

    private func explanation(ofDeleting message: UUID) -> String {
        let parts = node.parts(of: message, with: contact.id)
        let files = parts.filter { if case .file = $0.body { true } else { false } }.count
        let what = switch (files, parts.count - files) {
        case (0, _): "The message is"
        case (1, 0): "The file is"
        case (_, 0): "The \(files) files are"
        case (1, _): "The message and its file are"
        default: "The message and its \(files) files are"
        }
        if node.acceptsChanges(contact.id) == false {
            return "\(what) removed from your Mac. "
                + "\(contact.name) needs a newer version of ShareThing before their copy can be removed."
        }
        if node.status(of: contact.id) == .online {
            return "\(what) removed from your Mac and from \(contact.name)'s."
        }
        return "\(what) removed from your Mac now, and from \(contact.name)'s when you're connected again."
    }

    /// The space that a scroll bar takes if it is always visible.
    private var scrollerWidth: CGFloat {
        NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }

    private var source: MessageSource {
        let (current, version) = (node.messages(with: contact.id), node.version(of: contact.id))
        guard let results else {
            return MessageSource(
                filter: MessageFilter(), messages: current, version: version, matches: nil, model: model)
        }
        // Messages change in place as they are delivered. After one was added, edited, or
        // deleted, positions are out of date until the next search finishes.
        let messages = version == results.version ? current : results.messages
        return MessageSource(
            filter: results.filter, messages: messages, version: results.version, matches: results.matches, model: model)
    }

    private func model(of message: ChatMessage, after previous: ChatMessage?, query: String) -> RowModel {
        let isEdited = message.isMine && edit?.contact == contact.id && edit?.message == message.messageID
        return RowModel(
            message: message,
            author: startsGroup(message, after: previous) ? message.isMine ? node.displayName : contact.name : nil,
            fileURL: node.fileURL(of: message, with: contact.id),
            progress: node.progress(of: message.id), query: query,
            isFirstPart: previous?.messageID != message.messageID, edit: isEdited ? edit : nil, canEdit: edit == nil)
    }

    /// Messages in a row from the same person share one heading, unless they are five minutes apart.
    private func startsGroup(_ message: ChatMessage, after previous: ChatMessage?) -> Bool {
        guard let previous else { return true }
        return previous.isMine != message.isMine || message.sentAt.timeIntervalSince(previous.sentAt) > 300
    }
}
