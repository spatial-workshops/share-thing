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
    public let body: MessageBody
    public var state: State

    static func precedes(_ a: ChatMessage, _ b: ChatMessage) -> Bool {
        a.order != b.order ? a.order < b.order : a.id.uuidString < b.id.uuidString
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
