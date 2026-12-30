import CryptoKit
import Foundation

/// The first thing each side sends, in the clear.
struct Hello: Codable {
    static let currentVersion = 1
    var version = Hello.currentVersion
    let identity: Data
    let ephemeral: Data
}

/// The first encrypted thing each side sends. Proves ownership of `Hello.identity`.
struct Introduction: Codable {
    let signature: Data
    let name: String
    let hostName: String?
    let port: UInt16
    /// Nil from versions that can't change messages after they were sent.
    var features: [String]?

    /// Understands `Frame.delete`, and messages that come again with a higher revision.
    static let changes = "changes"
}

struct WireMessage: Codable, Sendable {
    let id: UUID
    let order: Int64
    let sentAt: Date
    let body: MessageBody
    var part: MessagePart?
    /// An edited message is sent again with a higher revision.
    var revision: Int?
}

enum Access: String, Codable, Sendable {
    case granted, pending, declined
}

/// Everything sent after the handshake, apart from file contents.
enum Frame: Codable, Sendable {
    case access(Access)
    case message(WireMessage)
    /// The message (and its file, if any) is safely stored.
    case ack(UUID)
    /// Ready to receive this file's contents.
    case want(UUID)
    case reject(UUID, reason: String)
    case fileEnd(UUID, sha256: Data)
    /// Remove these messages of mine. Only for those who understand `Introduction.changes`.
    case delete([UUID])
    /// They are gone, or were never here.
    case deleted([UUID])
    case ping
}

enum Packet {
    case frame(Frame)
    case chunk(UUID, Data)

    func encoded() throws -> Data {
        switch self {
        case .frame(let frame):
            return Data([0]) + (try JSONEncoder().encode(frame))
        case .chunk(let id, let bytes):
            var data = Data(capacity: 17 + bytes.count)
            data.append(1)
            withUnsafeBytes(of: id.uuid) { data.append(contentsOf: $0) }
            data.append(bytes)
            return data
        }
    }

    init(decoding data: Data) throws {
        switch data.first {
        case 0:
            self = .frame(try JSONDecoder().decode(Frame.self, from: Data(data.dropFirst())))
        case 1 where data.count >= 17:
            let bytes = [UInt8](data.dropFirst().prefix(16))
            let id = bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
            self = .chunk(id, Data(data.dropFirst(17)))
        default:
            throw ShareError("Received data this version doesn't understand.")
        }
    }
}

/// This Mac's long-term key pair. The public half is its peer ID.
public struct Identity: Sendable {
    let key: Curve25519.Signing.PrivateKey

    init() { key = Curve25519.Signing.PrivateKey() }
    init(rawRepresentation: Data) throws {
        key = try Curve25519.Signing.PrivateKey(rawRepresentation: rawRepresentation)
    }

    public var peerID: String { Self.peerID(for: key.publicKey.rawRepresentation) }

    static func peerID(for publicKey: Data) -> String {
        publicKey.map { String(format: "%02x", $0) }.joined()
    }
}

enum Role: String, Sendable {
    case dialer, listener
    var other: Role { self == .dialer ? .listener : .dialer }
}

/// The encrypted channel agreed by two `Hello`s.
///
/// Both sides exchange one-time X25519 keys, derive one ChaCha20-Poly1305 key per direction,
/// and then sign a hash of both hellos with their identity key. Someone in the middle can't
/// produce that signature, and past traffic stays private if an identity key leaks later.
struct SecureChannel {
    private let transcript: Data
    private let role: Role
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    /// `mine` and `theirs` are the encoded hellos, exactly as they went over the wire.
    init(role: Role, ephemeral: Curve25519.KeyAgreement.PrivateKey, theirEphemeral: Data, mine: Data, theirs: Data) throws {
        let (first, second) = role == .dialer ? (mine, theirs) : (theirs, mine)
        var hash = SHA256()
        hash.update(data: Data("ShareThing handshake 1".utf8))
        for hello in [first, second] {
            withUnsafeBytes(of: UInt32(hello.count).bigEndian) { hash.update(bufferPointer: $0) }
            hash.update(data: hello)
        }
        let transcript = Data(hash.finalize())
        let secret = try ephemeral.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: theirEphemeral))
        func key(from sender: Role) -> SymmetricKey {
            secret.hkdfDerivedSymmetricKey(
                using: SHA256.self, salt: transcript, sharedInfo: Data(sender.rawValue.utf8), outputByteCount: 32)
        }
        self.role = role
        self.transcript = transcript
        sendKey = key(from: role)
        receiveKey = key(from: role.other)
    }

    func signature(by identity: Identity) throws -> Data {
        try identity.key.signature(for: transcript + Data(role.rawValue.utf8))
    }

    func isValid(signature: Data, from publicKey: Data) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return false }
        return key.isValidSignature(signature, for: transcript + Data(role.other.rawValue.utf8))
    }

    mutating func seal(_ plain: Data) throws -> Data {
        let box = try ChaChaPoly.seal(plain, using: sendKey, nonce: Self.nonce(sent))
        sent += 1
        var sealed = Data(capacity: plain.count + 16)
        sealed.append(box.ciphertext)
        sealed.append(box.tag)
        return sealed
    }

    mutating func open(_ sealed: Data) throws -> Data {
        guard sealed.count >= 16 else { throw ShareError("Received a damaged message.") }
        let box = try ChaChaPoly.SealedBox(
            nonce: Self.nonce(received), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
        let plain = try ChaChaPoly.open(box, using: receiveKey)
        received += 1
        return plain
    }

    private static func nonce(_ counter: UInt64) throws -> ChaChaPoly.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.bigEndian) { bytes.append(contentsOf: $0) }
        return try ChaChaPoly.Nonce(data: bytes)
    }
}
