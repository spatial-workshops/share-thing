import CryptoKit
import Foundation
import Network

/// What the other side told us about itself. `id` is proven by the handshake; the rest is only claimed.
struct RemotePeer: Sendable {
    let id: String
    let name: String
    let hostName: String?
    let port: UInt16
    /// The IP address the connection really came from or went to.
    let ipAddress: String?
    /// Whether it can edit and delete messages that it already has.
    let acceptsChanges: Bool
}

@MainActor protocol PeerLinkDelegate: AnyObject, Sendable {
    /// Returns where to store the file when `frame` announces one that should be received.
    func link(_ link: PeerLink, received frame: Frame) -> URL?
    func link(_ link: PeerLink, file id: UUID, progress: Double)
    func link(_ link: PeerLink, finishedFile id: UUID)
    func link(_ link: PeerLink, failedFile id: UUID, reason: String)
}

/// One encrypted TCP connection to another Mac.
actor PeerLink {
    struct Profile: Sendable {
        let identity: Identity
        let name: String
        let hostName: String?
        let port: UInt16
    }

    static let chunkSize = 256 * 1024
    private static let maximumPacket = 4 * 1024 * 1024
    private static let maximumHandshakePacket = 4096
    private static let maximumIncomingFiles = 64

    nonisolated let role: Role
    private nonisolated let connection: NWConnection
    private let profile: Profile
    private var channel: SecureChannel?
    private var incoming: [UUID: IncomingFile] = [:]
    private var lastHeard = ContinuousClock.now

    init(connection: NWConnection, role: Role, profile: Profile) {
        self.connection = connection
        self.role = role
        self.profile = profile
    }

    static func dialing(_ address: PeerAddress, profile: Profile) -> PeerLink {
        let connection = NWConnection(
            host: NWEndpoint.Host(address.host), port: NWEndpoint.Port(rawValue: address.port)!, using: .tcp)
        return PeerLink(connection: connection, role: .dialer, profile: profile)
    }

    nonisolated func close() {
        connection.cancel()
    }

    var idleTime: Duration { ContinuousClock.now - lastHeard }

    // MARK: Handshake

    func open(timeout: Duration) async throws -> RemotePeer {
        let connection = connection
        let timer = Task {
            try await Task.sleep(for: timeout)
            connection.cancel()
        }
        defer { timer.cancel() }
        do {
            return try await handshake()
        } catch {
            connection.cancel()
            throw error
        }
    }

    private func handshake() async throws -> RemotePeer {
        try await connect()

        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let mine = try JSONEncoder().encode(Hello(
            identity: profile.identity.key.publicKey.rawRepresentation,
            ephemeral: ephemeral.publicKey.rawRepresentation))
        transmit(mine)
        let theirs = try await receivePacket(limit: Self.maximumHandshakePacket)
        let hello = try JSONDecoder().decode(Hello.self, from: theirs)
        guard hello.version == Hello.currentVersion else {
            throw ShareError("They have a different version of ShareThing.")
        }

        var channel = try SecureChannel(
            role: role, ephemeral: ephemeral, theirEphemeral: hello.ephemeral, mine: mine, theirs: theirs)
        let introduction = Introduction(
            signature: try channel.signature(by: profile.identity),
            name: String(profile.name.prefix(100)), hostName: profile.hostName, port: profile.port,
            features: [Introduction.changes])
        transmit(try channel.seal(try JSONEncoder().encode(introduction)))
        let reply = try channel.open(try await receivePacket(limit: Self.maximumHandshakePacket))
        let theirIntroduction = try JSONDecoder().decode(Introduction.self, from: reply)
        guard channel.isValid(signature: theirIntroduction.signature, from: hello.identity) else {
            throw ShareError("Their identity could not be verified.")
        }
        self.channel = channel
        lastHeard = .now

        var ipAddress: String?
        if case .hostPort(let host, _)? = connection.currentPath?.remoteEndpoint {
            switch host {
            case .ipv4(let address): ipAddress = Self.text(address)
            case .ipv6(let address): ipAddress = address.asIPv4.map(Self.text) ?? "\(address)"
            default: break
            }
        }
        return RemotePeer(
            id: Identity.peerID(for: hello.identity), name: theirIntroduction.name,
            hostName: theirIntroduction.hostName, port: theirIntroduction.port, ipAddress: ipAddress,
            acceptsChanges: theirIntroduction.features?.contains(Introduction.changes) == true)
    }

    /// Without the interface suffix (`%en0`) that Network adds to some addresses. IPv4 doesn't need it.
    private static func text(_ address: IPv4Address) -> String {
        String("\(address)".prefix { $0 != "%" })
    }

    private func connect() async throws {
        let connection = connection
        let states = AsyncStream<NWConnection.State> { continuation in
            connection.stateUpdateHandler = { state in
                continuation.yield(state)
                if case .cancelled = state { continuation.finish() }
            }
        }
        connection.start(queue: DispatchQueue(label: "ShareThing.link"))
        for await state in states {
            switch state {
            case .ready:
                return
            case .waiting(let error):
                if case .localNetworkDenied? = connection.currentPath?.unsatisfiedReason {
                    throw ShareError(
                        "ShareThing isn't allowed on the local network. Turn it on in System Settings > Privacy & Security > Local Network.")
                }
                throw error
            case .failed(let error):
                throw error
            default:
                continue
            }
        }
        throw ShareError("The connection timed out.")
    }

    // MARK: Sending

    /// Queues a frame without waiting for it to leave. Frames go out in the order they are posted.
    func post(_ frame: Frame) {
        guard let packet = try? Packet.frame(frame).encoded() else { return }
        transmitSealed(packet) { _ in }
    }

    /// Sends a file's contents. Other frames can go out between its chunks.
    func sendFile(_ id: UUID, at url: URL, progress: @MainActor @Sendable (Double) -> Void) async throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        var hash = SHA256()
        var sent: UInt64 = 0
        var reported = ContinuousClock.now
        while let bytes = try handle.read(upToCount: Self.chunkSize), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
            let packet = try Packet.chunk(id, bytes).encoded()
            // Waiting here is what keeps a large file from being read into memory at once.
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                transmitSealed(packet) { error in
                    if let error { done.resume(throwing: error) } else { done.resume() }
                }
            }
            sent += UInt64(bytes.count)
            if ContinuousClock.now - reported > .milliseconds(100) {
                reported = .now
                await progress(Double(sent) / Double(max(size, 1)))
            }
        }
        post(.fileEnd(id, sha256: Data(hash.finalize())))
    }

    private func transmitSealed(_ packet: Data, completion: @escaping @Sendable (Error?) -> Void) {
        do {
            guard let sealed = try channel?.seal(packet) else { throw ShareError("Not connected.") }
            transmit(sealed, completion: completion)
        } catch {
            completion(error)
        }
    }

    private func transmit(_ data: Data, completion: @escaping @Sendable (Error?) -> Void = { _ in }) {
        var packet = Data(capacity: data.count + 4)
        withUnsafeBytes(of: UInt32(data.count).bigEndian) { packet.append(contentsOf: $0) }
        packet.append(data)
        connection.send(content: packet, completion: .contentProcessed { completion($0) })
    }

    // MARK: Receiving

    /// Handles everything the other side sends. Returns when the connection ends.
    func run(delegate: any PeerLinkDelegate) async {
        do {
            while true {
                let sealed = try await receivePacket(limit: Self.maximumPacket)
                guard let plain = try channel?.open(sealed) else { break }
                lastHeard = .now
                try await handle(Packet(decoding: plain), delegate: delegate)
            }
        } catch {
            // Any error ends the connection. The node reconnects and resends what wasn't acknowledged.
        }
        connection.cancel()
        incoming.values.forEach { $0.discard() }
        incoming = [:]
    }

    private var lastProgress = ContinuousClock.now

    private func handle(_ packet: Packet, delegate: any PeerLinkDelegate) async throws {
        switch packet {
        case .chunk(let id, let bytes):
            guard let file = incoming[id] else { return }
            do {
                try file.append(bytes)
            } catch {
                await fail(id, error, delegate: delegate)
                return
            }
            if ContinuousClock.now - lastProgress > .milliseconds(100) {
                lastProgress = .now
                await delegate.link(self, file: id, progress: Double(file.received) / Double(max(file.size, 1)))
            }

        case .frame(.fileEnd(let id, let sha256)):
            guard let file = incoming[id] else { return }
            do {
                try file.finish(sha256: sha256)
                incoming[id] = nil
                await delegate.link(self, finishedFile: id)
            } catch {
                await fail(id, error, delegate: delegate)
            }

        case .frame(.delete(let ids)):
            // What still arrives of these files is ignored.
            for id in ids { incoming.removeValue(forKey: id)?.discard() }
            _ = await delegate.link(self, received: .delete(ids))

        case .frame(let frame):
            guard let destination = await delegate.link(self, received: frame) else { return }
            guard case .message(let message) = frame, case .file(let info) = message.body else { return }
            incoming[message.id]?.discard()
            incoming[message.id] = nil
            do {
                guard incoming.count < Self.maximumIncomingFiles else {
                    throw ShareError("Too many files at once.")
                }
                incoming[message.id] = try IncomingFile(size: info.size, destination: destination)
                post(.want(message.id))
            } catch {
                await fail(message.id, error, delegate: delegate)
            }
        }
    }

    private func fail(_ id: UUID, _ error: Error, delegate: any PeerLinkDelegate) async {
        incoming[id]?.discard()
        incoming[id] = nil
        post(.reject(id, reason: error.localizedDescription))
        await delegate.link(self, failedFile: id, reason: error.localizedDescription)
    }

    private func receivePacket(limit: Int) async throws -> Data {
        let header = try await receive(4)
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        guard length > 0, length <= limit else { throw ShareError("Received a message that is too large.") }
        return try await receive(length)
    }

    private func receive(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let data, data.count == count {
                    done.resume(returning: data)
                } else {
                    done.resume(throwing: error ?? ShareError("The connection was closed."))
                }
            }
        }
    }
}
