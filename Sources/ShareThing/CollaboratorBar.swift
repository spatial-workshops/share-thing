import ShareThingCore
import SwiftUI

struct CollaboratorBar: View {
    @ObservedObject var node: ShareNode
    @ObservedObject var session: Session
    @State private var removing: Contact?

    var body: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(node.contacts) { contact in
                        tab(for: contact)
                    }
                }
            }
            .scrollIndicators(.never)
            .fixedSize(horizontal: false, vertical: true)
            SquareButton(symbol: "plus", label: "Add a collaborator") { session.sheet = .add }
        }
        .padding(12)
        .confirmationDialog(
            "Remove \(removing?.name ?? "")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { contact in
            Button("Remove", role: .destructive) { node.removeContact(contact.id) }
        } message: { _ in
            Text("This deletes your copy of the conversation, including its files. Save any files you need first.")
        }
    }

    private func tab(for contact: Contact) -> some View {
        let isSelected = contact.id == session.selection
        let status = node.status(of: contact.id)
        return Button {
            session.selection = contact.id
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .strokeBorder(lineWidth: Style.line)
                    .background(Circle().fill(status == .online ? AnyShapeStyle(.foreground) : AnyShapeStyle(.clear)))
                    .frame(width: 10, height: 10)
                Text(contact.name)
                    .font(contact.hasUnread ? .lexendBold() : .lexend())
                    .lineLimit(1)
                    .frame(maxWidth: 180)
                    .fixedSize()
                if contact.hasUnread { Text("•").font(.lexendBold(18)) }
            }
        }
        .buttonStyle(BlackButtonStyle(filled: isSelected))
        .help("\(contact.address.description)\n\(status.label)")
        .accessibilityLabel("\(contact.name), \(status.label)\(contact.hasUnread ? ", unread messages" : "")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .contextMenu {
            Button("Edit…") { session.sheet = .edit(contact) }
            Button("Remove…") { removing = contact }
        }
    }
}

extension ContactStatus {
    var label: String {
        switch self {
        case .online: "Online"
        case .offline: "Offline"
        case .awaitingApproval: "Waiting for them to accept"
        case .declined: "Declined"
        case .problem(let problem): problem
        }
    }

    /// Shown above the message field when messages aren't getting through.
    func explanation(for name: String) -> String? {
        switch self {
        case .online: nil
        case .offline: "\(name) is offline. Your messages will be delivered when they're back."
        case .awaitingApproval: "Waiting for \(name) to accept. Your messages will be delivered then."
        case .declined: "\(name) declined to connect."
        case .problem(let problem): problem
        }
    }
}
