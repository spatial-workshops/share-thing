import AppKit
import ShareThingCore
import SwiftUI
import UniformTypeIdentifiers

/// What has been typed and attached for one collaborator but not sent.
struct Draft {
    struct Attachment: Identifiable {
        var id = UUID()
        let url: URL
    }
    var text = ""
    var attachments: [Attachment] = []
    var isEmpty: Bool {
        attachments.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct ContentView: View {
    @ObservedObject var node: ShareNode
    @ObservedObject var session: Session

    @State private var drafts: [UUID: Draft] = [:]
    @State private var isDropTarget = false
    @State private var isChoosingFile = false
    /// The message that the chosen files are for. Nil for the one being written.
    @State private var fileTarget: MessageEdit?
    @State private var error: String?

    private var selected: Contact? { node.contacts.first { $0.id == session.selection } }

    var body: some View {
        content
            .frame(minWidth: 420, minHeight: 360)
            .background(.paper)
            .overlay { if isDropTarget, let selected { dropHint(for: selected) } }
            .dropDestination(for: URL.self) { urls, _ in
                attach(urls)
            } isTargeted: {
                isDropTarget = $0
            }
            .fileImporter(
                isPresented: $isChoosingFile, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true
            ) { result in
                guard case .success(let urls) = result else { return }
                if let fileTarget { fileTarget.attach(urls) } else { attach(urls) }
            }
            .sheet(item: $session.sheet) { sheet(for: $0) }
            .modifier(ReadTracker(node: node, session: session))
    }

    private var content: some View {
        VStack(spacing: 0) {
            CollaboratorBar(node: node, session: session)
            Line()
            banners
            if let selected {
                conversation(with: selected)
            } else {
                welcome
            }
        }
    }

    @ViewBuilder private var banners: some View {
        if let problem = node.listenerProblem {
            Banner(text: problem, action: "Settings…") { session.sheet = .settings }
        }
        if let notice = error ?? node.notice {
            Banner(text: notice, action: "Dismiss") {
                error = nil
                node.notice = nil
            }
        }
        ForEach(node.requests) { request in
            RequestBanner(request: request) {
                if let contact = node.acceptRequest(request.peerID) { session.selection = contact.id }
            } decline: {
                node.declineRequest(request.peerID)
            }
        }
    }

    private func dropHint(for contact: Contact) -> some View {
        Text("Share with \(contact.name)")
            .font(.lexendBold(20))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.paper.opacity(0.9))
            .border(.ink, width: 6)
            .allowsHitTesting(false)
    }

    private func sheet(for sheet: Session.Sheet) -> some View {
        Group {
            switch sheet {
            case .add: ContactSheet(node: node, session: session, contact: nil)
            case .edit(let contact): ContactSheet(node: node, session: session, contact: contact)
            case .settings: SettingsSheet(node: node)
            }
        }
        .font(.lexend())
        .foregroundStyle(.ink)
        .background(.paper)
    }

    private func conversation(with contact: Contact) -> some View {
        ConversationView(
            node: node, session: session, contact: contact,
            draft: Binding(get: { drafts[contact.id] ?? Draft() }, set: { drafts[contact.id] = $0 }),
            chooseFile: {
                fileTarget = $0
                isChoosingFile = true
            },
            attach: { attach($0) },
            send: { send(to: contact.id) })
            // A new view for each collaborator, so that each starts at the newest message without a filter.
            .id(contact.id)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add someone on your network to start sharing.")
            Button("Add Collaborator…") { session.sheet = .add }
                .buttonStyle(BlackButtonStyle(filled: true))
            if let host = ShareNode.hostName {
                Text("Others can add you as \(PeerAddress(host: host, port: node.port).description)")
                    .textSelection(.enabled)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }

    @discardableResult
    private func attach(_ urls: [URL]) -> Bool {
        let files = urls.filter(\.isFileURL)
        guard let selected, !files.isEmpty else { return false }
        drafts[selected.id, default: Draft()].attachments += files.map { Draft.Attachment(url: $0) }
        return true
    }

    private func send(to contact: UUID) {
        guard let draft = drafts[contact], !draft.isEmpty else { return }
        let message = UUID()
        do {
            let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { try node.sendText(text, to: contact, in: message) }
        } catch {
            self.error = error.localizedDescription
            return
        }
        drafts[contact] = nil
        Task {
            for attachment in draft.attachments {
                do {
                    try await node.sendFile(at: attachment.url, to: contact, in: message)
                } catch {
                    self.error = "\(attachment.url.lastPathComponent) wasn't shared: \(error.localizedDescription)"
                    drafts[contact, default: Draft()].attachments.append(attachment)
                }
            }
        }
    }
}

/// The messages, the filter bar, and the message field.
private struct ConversationView: View {
    @ObservedObject var node: ShareNode
    @ObservedObject var session: Session
    let contact: Contact
    @Binding var draft: Draft
    let chooseFile: (MessageEdit?) -> Void
    let attach: ([URL]) -> Void
    let send: () -> Void

    @State private var results: SearchResults?

    private struct Search: Hashable {
        let filter: MessageFilter
        let version: Int
    }

    var body: some View {
        // Until a search finishes, the previous results stay.
        let filter = session.filter.applied
        let shown = filter.isEmpty ? nil : results
        VStack(spacing: 0) {
            TranscriptView(
                node: node, contact: contact, results: shown, isFilterBarShown: $session.isFilterBarShown,
                edit: $session.edit, chooseFile: chooseFile)
            Line()
            if session.isFilterBarShown {
                FilterBar(filter: $session.filter, matchCount: shown?.matches.count) {
                    session.isFilterBarShown = false
                }
                Line()
            }
            ComposerView(
                recipient: contact.name, draft: $draft,
                wantsFocus: !session.isFilterBarShown && session.edit?.contact != contact.id,
                chooseFile: { chooseFile(nil) }, attach: attach,
                send: {
                    // Show the message that is being sent.
                    if !draft.isEmpty { session.filter = MessageFilter() }
                    send()
                })
        }
        .task(id: Search(filter: filter, version: node.version(of: contact.id))) { await search() }
    }

    private func search() async {
        let filter = session.filter.applied
        guard !filter.isEmpty else {
            results = nil
            return
        }
        let (messages, version) = (node.messages(with: contact.id), node.version(of: contact.id))
        guard let matches = try? await node.search(filter, in: contact.id), !Task.isCancelled else { return }
        results = SearchResults(filter: filter, messages: messages, version: version, matches: matches)
    }
}

/// Keeps a collaborator selected, marks what is on screen as read, and counts the rest on the Dock icon.
private struct ReadTracker: ViewModifier {
    @ObservedObject var node: ShareNode
    @ObservedObject var session: Session
    @Environment(\.controlActiveState) private var windowState

    private var selected: Contact? { node.contacts.first { $0.id == session.selection } }
    private var waitingCount: Int { node.contacts.filter(\.hasUnread).count + node.requests.count }

    func body(content: Content) -> some View {
        content
            .onAppear {
                select(from: node.contacts.map(\.id))
                markRead(windowState)
                showBadge(waitingCount)
            }
            .onChange(of: node.contacts.map(\.id)) { select(from: $0) }
            .onChange(of: selected?.hasUnread) { _ in markRead(windowState) }
            // When messages arrive together, a later one can make the conversation unread again unseen by the line above.
            .onChange(of: selected.map { node.messages(with: $0.id).count }) { _ in markRead(windowState) }
            .onChange(of: session.selection) { _ in markRead(windowState) }
            .onChange(of: windowState) { markRead($0) }
            .onChange(of: session.filter.isEmpty) { _ in markRead(windowState) }
            .onChange(of: waitingCount) { showBadge($0) }
    }

    private func select(from contacts: [UUID]) {
        if !contacts.contains(where: { $0 == session.selection }) { session.selection = contacts.first }
        if let edit = session.edit, !contacts.contains(edit.contact) { session.edit = nil }
    }

    private func markRead(_ windowState: ControlActiveState) {
        // A filter can hide new messages.
        guard windowState != .inactive, session.filter.isEmpty, let selected, selected.hasUnread else { return }
        node.markRead(selected.id)
        session.notifier?.removeNotifications(from: selected.id)
    }

    private func showBadge(_ count: Int) {
        NSApp?.dockTile.badgeLabel = count == 0 ? nil : "\(count)"
    }
}

private struct Banner: View {
    let text: String
    let action: String
    let perform: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                Button(action, action: perform).buttonStyle(BlackButtonStyle())
            }
            .padding(12)
            Line()
        }
    }
}

private struct RequestBanner: View {
    let request: ConnectionRequest
    let accept: () -> Void
    let decline: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(request.name) wants to share with you").font(.lexendBold())
                    Text(request.address.description).font(.lexend(12))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Decline", action: decline).buttonStyle(BlackButtonStyle())
                Button("Accept", action: accept).buttonStyle(BlackButtonStyle(filled: true))
            }
            .padding(12)
            Line()
        }
    }
}
