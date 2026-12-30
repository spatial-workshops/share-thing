import ShareThingCore
import SwiftUI

/// Adds a collaborator, or edits one.
struct ContactSheet: View {
    @ObservedObject var node: ShareNode
    @ObservedObject var session: Session
    let contact: Contact?

    @State private var name: String
    @State private var address: String
    @Environment(\.dismiss) private var dismiss

    init(node: ShareNode, session: Session, contact: Contact?) {
        self.node = node
        self.session = session
        self.contact = contact
        _name = State(initialValue: contact?.name ?? "")
        _address = State(initialValue: contact?.address.description ?? "")
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var parsedAddress: PeerAddress? { PeerAddress(address) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(contact == nil ? "Add a collaborator" : "Edit collaborator").font(.lexendBold(18))
            LabeledField(label: "Name", prompt: "Alex", text: $name)
            LabeledField(label: "Address", prompt: "mycomputer.local or 192.168.1.20", text: $address)
            Text(address.isEmpty || parsedAddress != nil
                 ? "Port \(String(PeerAddress.defaultPort)) is used unless you add another, like 192.168.1.20:8888."
                 : "Enter a hostname or an IP address.")
                .fixedSize(horizontal: false, vertical: true)
                .font(.lexend(12))
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(BlackButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(contact == nil ? "Add" : "Save", action: save)
                    .buttonStyle(BlackButtonStyle(filled: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty || parsedAddress == nil)
            }
        }
        .padding(24)
        .frame(width: 400)
    }

    private func save() {
        guard let parsedAddress, !trimmedName.isEmpty else { return }
        if let contact {
            node.updateContact(contact.id, name: trimmedName, address: parsedAddress)
        } else {
            session.selection = node.addContact(name: trimmedName, address: parsedAddress).id
        }
        dismiss()
    }
}

struct SettingsSheet: View {
    @ObservedObject var node: ShareNode
    @State private var name: String
    @State private var port: String
    @Environment(\.dismiss) private var dismiss

    init(node: ShareNode) {
        self.node = node
        _name = State(initialValue: node.displayName)
        _port = State(initialValue: String(node.port))
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var parsedPort: UInt16? { UInt16(port).flatMap { $0 >= 1024 ? $0 : nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Settings").font(.lexendBold(18))
            LabeledField(label: "Your name", text: $name)
            LabeledField(label: "Port", prompt: String(PeerAddress.defaultPort), text: $port)
            Group {
                if let host = ShareNode.hostName {
                    Text("Others can add you as \(PeerAddress(host: host, port: parsedPort ?? node.port).description)")
                        .textSelection(.enabled)
                }
                if parsedPort == nil { Text("Choose a port from 1024 to 65535.") }
            }
            .font(.lexend(12))
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(BlackButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    if let parsedPort { node.updateSettings(displayName: trimmedName, port: parsedPort) }
                    dismiss()
                }
                .buttonStyle(BlackButtonStyle(filled: true))
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty || parsedPort == nil)
            }
        }
        .padding(24)
        .frame(width: 400)
    }
}
