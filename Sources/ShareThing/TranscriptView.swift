import AppKit
import QuickLook
import ShareThingCore
import SwiftUI

/// The messages that a filter found.
struct SearchResults {
    let filter: MessageFilter
    let messages: [ChatMessage]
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

    @StateObject private var position = TranscriptPosition()
    @State private var quickLook: URL?

    var body: some View {
        VStack(spacing: 0) {
            MessageList(
                source: source, position: position,
                newestOwnMessage: node.messages(with: contact.id).last { $0.isMine }?.id,
                actions: RowActions(
                    retry: { [node, contact] in node.retry($0, with: contact.id) }, quickLook: { quickLook = $0 }))
                .overlay {
                    if let results, results.matches.isEmpty {
                        Text("No messages match this filter.").foregroundStyle(.black.opacity(0.6))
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
    }

    /// The space that a scroll bar takes if it is always visible.
    private var scrollerWidth: CGFloat {
        NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }

    private var source: MessageSource {
        let current = node.messages(with: contact.id)
        guard let results else {
            return MessageSource(filter: MessageFilter(), messages: current, matches: nil, model: model)
        }
        // Messages change in place as they are delivered. After one was added, positions are
        // out of date until the next search finishes.
        let messages = current.count == results.messages.count ? current : results.messages
        return MessageSource(filter: results.filter, messages: messages, matches: results.matches, model: model)
    }

    private func model(of message: ChatMessage, after previous: ChatMessage?, query: String) -> RowModel {
        RowModel(
            message: message,
            author: startsGroup(message, after: previous) ? message.isMine ? node.displayName : contact.name : nil,
            fileURL: node.fileURL(of: message, with: contact.id),
            progress: node.progress(of: message.id), query: query)
    }

    /// Messages in a row from the same person share one heading, unless they are five minutes apart.
    private func startsGroup(_ message: ChatMessage, after previous: ChatMessage?) -> Bool {
        guard let previous else { return true }
        return previous.isMine != message.isMine || message.sentAt.timeIntervalSince(previous.sentAt) > 300
    }
}
