import Foundation

public struct Contact: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var address: PeerAddress
    /// The collaborator's public key. Nil until the first successful connection, then never changes.
    public var peerID: String?
    /// The address they last connected from. A fallback for when `address` stops working.
    public var lastSeen: PeerAddress?
    public var hasUnread = false
}

public struct FileInfo: Codable, Hashable, Sendable {
    public let name: String
    public let size: Int64
}

public enum MessageBody: Codable, Hashable, Sendable {
    case text(String)
    case file(FileInfo)
}

/// Says which entries were sent together, and in which order. Text and files are stored and delivered one by one,
/// but people see what was sent together as one message, and edit and delete it as one.
public struct MessagePart: Codable, Hashable, Sendable {
    let message: UUID
    /// The text comes before the files. Can be negative, because text can be added to a file later.
    let index: Int
}

/// One text or file in a conversation.
public struct ChatMessage: Identifiable, Codable, Hashable, Sendable {
    public enum State: Codable, Hashable, Sendable {
        /// Mine: not delivered yet. Theirs: the file has not fully arrived.
        case waiting
        case complete
        case failed(String)
    }

    public let id: UUID
    /// A logical clock. Sorting by it gives both sides the same order, even if their clocks disagree.
    public let order: Int64
    public let sentAt: Date
    public let isMine: Bool
    public internal(set) var body: MessageBody
    public var state: State
    /// Nil if nothing else was sent with it.
    var part: MessagePart?
    /// How often it was edited. Nil if never.
    var revision: Int?
    /// Mine: whether they have an earlier revision, so that only an edit is waiting.
    public internal(set) var hasEarlierDelivery: Bool?

    public var isEdited: Bool { (revision ?? 0) > 0 }
    /// The same for everything that was sent together.
    public var messageID: UUID { part?.message ?? id }

    static func precedes(_ a: ChatMessage, _ b: ChatMessage) -> Bool {
        if a.order != b.order { return a.order < b.order }
        if a.messageID != b.messageID { return a.messageID.uuidString < b.messageID.uuidString }
        let (first, second) = (a.part?.index ?? 0, b.part?.index ?? 0)
        return first != second ? first < second : a.id.uuidString < b.id.uuidString
    }
}

/// Someone who connected to us and is not a collaborator yet.
public struct ConnectionRequest: Identifiable, Hashable, Sendable {
    public var id: String { peerID }
    public let peerID: String
    public let name: String
    public let address: PeerAddress
    let lastSeen: PeerAddress?
}

public enum ContactStatus: Hashable, Sendable {
    case offline
    case online
    /// Connected, but they have not accepted us yet.
    case awaitingApproval
    case declined
    case problem(String)
}

public struct ShareError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
