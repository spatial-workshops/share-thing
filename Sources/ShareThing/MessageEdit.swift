import Foundation
import ShareThingCore

/// The changes being made to a message that was already sent.
@MainActor
final class MessageEdit: ObservableObject, Equatable {
    let contact: UUID
    /// A `ChatMessage.messageID`.
    let message: UUID
    let recipient: String
    /// The message's own files have the ID of their entry in the conversation.
    private let files: Set<UUID>

    @Published var draft: Draft
    @Published private(set) var problem: String?
    @Published private(set) var isSaving = false

    /// Nil if there is no such message of mine.
    init?(message: UUID, with contact: Contact, in node: ShareNode) {
        let parts = node.parts(of: message, with: contact.id)
        guard !parts.isEmpty else { return nil }
        var draft = Draft()
        for part in parts {
            switch part.body {
            case .text(let text):
                draft.text = text
            case .file:
                guard let url = node.fileURL(of: part, with: contact.id) else { continue }
                draft.attachments.append(Draft.Attachment(id: part.id, url: url))
            }
        }
        self.contact = contact.id
        self.message = message
        recipient = contact.name
        files = Set(draft.attachments.map(\.id))
        self.draft = draft
    }

    func attach(_ urls: [URL]) {
        draft.attachments += urls.filter(\.isFileURL).map { Draft.Attachment(url: $0) }
    }

    /// Returns whether the changes were made.
    func save(in node: ShareNode) async -> Bool {
        guard !isSaving, !draft.isEmpty else { return false }
        isSaving = true
        defer { isSaving = false }
        do {
            try await node.editMessage(
                message, with: contact, text: draft.text,
                removing: files.subtracting(draft.attachments.map(\.id)),
                adding: draft.attachments.filter { !files.contains($0.id) }.map(\.url))
            return true
        } catch {
            problem = "The message wasn't changed. \(error.localizedDescription)"
            return false
        }
    }

    nonisolated static func == (a: MessageEdit, b: MessageEdit) -> Bool { a === b }
}
