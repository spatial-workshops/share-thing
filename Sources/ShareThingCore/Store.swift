import Foundation

struct SavedState: Codable {
    var displayName: String
    var port: UInt16
    var contacts: [Contact] = []
    var blocked: Set<String> = []
}

/// Everything ShareThing keeps on disk:
///
///     identity.key                         this Mac's private key
///     state.json                           settings and collaborators
///     conversations/<contact>.jsonl        one JSON message per line; a later line replaces an earlier one
///     conversations/<contact>.deleted      messages that the collaborator still has to delete
///     files/<contact>/<message>/<name>     every shared file, sent or received
struct Store: Sendable {
    let root: URL

    init(root: URL) throws {
        self.root = root
        for folder in [root, root.appendingPathComponent("conversations"), root.appendingPathComponent("files")] {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    // MARK: Identity and state

    func loadIdentity() throws -> Identity {
        let url = root.appendingPathComponent("identity.key")
        if FileManager.default.fileExists(atPath: url.path) {
            return try Identity(rawRepresentation: Data(contentsOf: url))
        }
        let identity = Identity()
        guard FileManager.default.createFile(
            atPath: url.path, contents: identity.key.rawRepresentation, attributes: [.posixPermissions: 0o600])
        else { throw ShareError("ShareThing couldn't save its identity in \(root.path).") }
        return identity
    }

    private var stateURL: URL { root.appendingPathComponent("state.json") }

    func loadState() throws -> SavedState? {
        guard FileManager.default.fileExists(atPath: stateURL.path) else { return nil }
        return try JSONDecoder().decode(SavedState.self, from: Data(contentsOf: stateURL))
    }

    func save(_ state: SavedState) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: stateURL, options: .atomic)
    }

    // MARK: Conversations

    private func conversationURL(_ contact: UUID) -> URL {
        root.appendingPathComponent("conversations/\(contact.uuidString).jsonl")
    }

    func loadConversation(_ contact: UUID) throws -> [ChatMessage] {
        let url = conversationURL(contact)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        var messages: [UUID: ChatMessage] = [:]
        var lines = 0
        let decoder = JSONDecoder()
        for line in data.split(separator: UInt8(ascii: "\n")) {
            lines += 1
            // A crash can leave half a line at the end. Skip it.
            guard let message = try? decoder.decode(ChatMessage.self, from: Data(line)) else { continue }
            messages[message.id] = message
        }
        let sorted = messages.values.sorted(by: ChatMessage.precedes)
        if lines != sorted.count || data.last != UInt8(ascii: "\n") {
            try rewriteConversation(contact, with: sorted)
        }
        return sorted
    }

    /// Replaces a whole conversation, so that nothing is left of earlier versions of its messages.
    func rewriteConversation(_ contact: UUID, with messages: [ChatMessage]) throws {
        try messages.reduce(into: Data()) { $0 += try encodeLine($1) }
            .write(to: conversationURL(contact), options: .atomic)
    }

    private func deletionsURL(_ contact: UUID) -> URL {
        root.appendingPathComponent("conversations/\(contact.uuidString).deleted")
    }

    /// Messages that were deleted here, and that the collaborator has not confirmed deleting.
    func loadDeletions(_ contact: UUID) throws -> Set<UUID> {
        let url = deletionsURL(contact)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode(Set<UUID>.self, from: Data(contentsOf: url))
    }

    func saveDeletions(_ deletions: Set<UUID>, of contact: UUID) throws {
        try JSONEncoder().encode(deletions).write(to: deletionsURL(contact), options: .atomic)
    }

    func append(_ message: ChatMessage, to contact: UUID) throws {
        let url = conversationURL(contact)
        if !FileManager.default.fileExists(atPath: url.path) {
            try Data().write(to: url)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: encodeLine(message))
    }

    private func encodeLine(_ message: ChatMessage) throws -> Data {
        try JSONEncoder().encode(message) + Data("\n".utf8)
    }

    func deleteConversation(_ contact: UUID) {
        try? FileManager.default.removeItem(at: conversationURL(contact))
        try? FileManager.default.removeItem(at: deletionsURL(contact))
        try? FileManager.default.removeItem(at: root.appendingPathComponent("files/\(contact.uuidString)"))
    }

    // MARK: Files

    private func fileFolder(contact: UUID, message: UUID) -> URL {
        root.appendingPathComponent("files/\(contact.uuidString)/\(message.uuidString)")
    }

    /// Does nothing if the message has no file.
    func deleteFile(contact: UUID, message: UUID) throws {
        let folder = fileFolder(contact: contact, message: message)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    func fileURL(contact: UUID, message: UUID, name: String) -> URL {
        fileFolder(contact: contact, message: message)
            .appendingPathComponent(Self.safeFileName(name), isDirectory: false)
    }

    /// Where a message's file is. Nil if there is no file or it has not arrived yet.
    func fileURL(of message: ChatMessage, contact: UUID) -> URL? {
        guard case .file(let info) = message.body, message.isMine || message.state == .complete else { return nil }
        return fileURL(contact: contact, message: message.id, name: info.name)
    }

    /// Reduces a name chosen by another computer to one that can't leave its folder or hide itself.
    static func safeFileName(_ name: String) -> String {
        var safe = String(name.unicodeScalars.map { scalar -> Character in
            scalar == "/" || scalar == ":" || CharacterSet.controlCharacters.contains(scalar) ? "_" : Character(scalar)
        })
        while safe.hasPrefix(".") { safe.removeFirst() }
        if safe.trimmingCharacters(in: .whitespaces).isEmpty { return "file" }
        // File systems allow 255 bytes. Shorten the name rather than the extension.
        if safe.utf8.count > 240 {
            let fileExtension = (safe as NSString).pathExtension
            let suffix = fileExtension.isEmpty || fileExtension.utf8.count > 20 ? "" : ".\(fileExtension)"
            while safe.utf8.count > 240 - suffix.utf8.count { safe.removeLast() }
            safe += suffix
        }
        return safe
    }

    /// Copies a file into the store, or a zip of it if it is a folder. On APFS, copying takes no extra space.
    func importFile(at source: URL, contact: UUID, message: UUID) throws -> (url: URL, info: FileInfo) {
        let source = source.resolvingSymlinksInPath()
        let isFolder = try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory ?? false
        let name = Self.safeFileName(source.lastPathComponent + (isFolder ? ".zip" : ""))
        let destination = fileURL(contact: contact, message: message, name: name)
        let folder = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // The coordinator downloads iCloud files that are not on this Mac, and zips folders.
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(
            readingItemAt: source, options: isFolder ? .forUploading : [], error: &coordinationError
        ) { readable in
            do {
                try FileManager.default.copyItem(at: readable, to: destination)
            } catch {
                copyError = error
            }
        }
        do {
            if let error = copyError ?? coordinationError { throw error }
            let size = try FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? Int64 ?? 0
            return (destination, FileInfo(name: name, size: size))
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}
