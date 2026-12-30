import Combine
import Foundation
import Network
import SystemConfiguration

/// The app's model. Listens for collaborators, stays connected to them, and keeps both sides' history the same.
@MainActor
public final class ShareNode: ObservableObject {
    public struct Timing: Sendable {
        public var tick: Duration = .seconds(1)
        public var pingEvery = 5
        public var idleLimit: Duration = .seconds(20)
        public var connectTimeout: Duration = .seconds(8)
        /// How many ticks to wait before dialing again, by number of failures.
        public var retryTicks = [2, 3, 5, 10, 15]
        public init() {}
    }

    @Published public private(set) var contacts: [Contact] = []
    @Published public private(set) var requests: [ConnectionRequest] = []
    @Published public private(set) var displayName: String
    @Published public private(set) var port: UInt16
    /// The port actually in use. Nil while not listening.
    @Published public private(set) var listeningPort: UInt16?
    @Published public private(set) var listenerProblem: String?
    /// Something went wrong that the user should know about.
    @Published public var notice: String?

    /// Called for each new message from a collaborator, once its file, if it has one, has arrived.
    public var onReceive: (ChatMessage, Contact) -> Void = { _, _ in }

    /// Called when a collaborator deleted messages, with their IDs.
    public var onDelete: (Set<UUID>) -> Void = { _ in }

    @Published private var conversations: [UUID: [ChatMessage]] = [:]
    @Published private var statuses: [UUID: ContactStatus] = [:]
    @Published private var progress: [UUID: Double] = [:]

    /// Counts everything that changes which messages there are or what they say, but not their state.
    private var versions: [UUID: Int] = [:]
    /// By contact ID: messages deleted here that the collaborator may still have.
    private var deletions: [UUID: Set<UUID>] = [:]
    /// By `ChatMessage.messageID`. Files that were still being copied when their message was deleted don't join it.
    private var deletedMessages: Set<UUID> = []

    private let store: Store
    private let identity: Identity
    private let timing: Timing
    private var blocked: Set<String>
    private var listener: NWListener?
    private var ticker: Task<Void, Never>?
    private var ticks = 0
    private var handshakes = 0

    private struct ActiveLink {
        let link: PeerLink
        var access = Access.pending
        let acceptsChanges: Bool
        /// Messages already sent on this connection, so they aren't sent twice, and which revision was sent.
        /// An edit waits until the revision before it is acknowledged, so an acknowledgment is always for this one.
        var offered: [UUID: Int] = [:]
        /// Deletions already sent on this connection.
        var offeredDeletions: Set<UUID> = []
        var files: [UUID] = []
        /// The file that `fileTask` is sending.
        var sending: UUID?
        var fileTask: Task<Void, Never>?
    }
    private struct Dialing {
        var link: PeerLink?
        var failures = 0
        var nextTick = 0
    }
    /// By peer ID.
    private var links: [String: ActiveLink] = [:]
    /// By contact ID.
    private var dialing: [UUID: Dialing] = [:]
    /// The receiving end of our connection to ourselves, when the user added this Mac as a collaborator.
    /// It answers like another computer would, so that everything sent comes back as a received copy.
    private var echo: PeerLink?

    public var peerID: String { identity.peerID }

    /// - Parameter port: Overrides the saved port. 0 picks any free one.
    public init(dataFolder: URL, port: UInt16? = nil, timing: Timing = Timing()) throws {
        store = try Store(root: dataFolder)
        identity = try store.loadIdentity()
        self.timing = timing
        let saved = try store.loadState()
        displayName = saved?.displayName ?? Self.defaultName
        self.port = port ?? saved?.port ?? PeerAddress.defaultPort
        blocked = saved?.blocked ?? []
        contacts = saved?.contacts ?? []
        for contact in contacts {
            let messages = try store.loadConversation(contact.id)
            let deleted = try store.loadDeletions(contact.id)
            let kept = messages.filter { !deleted.contains($0.id) }
            // The app stopped in the middle of deleting. Finish it.
            if kept.count != messages.count { try store.rewriteConversation(contact.id, with: kept) }
            for id in deleted { try? store.deleteFile(contact: contact.id, message: id) }
            conversations[contact.id] = kept
            deletions[contact.id] = deleted
        }
    }

    private static var defaultName: String {
        let name = NSFullUserName()
        return name.isEmpty ? "Me" : name
    }

    /// This Mac's Bonjour name, such as `mycomputer.local`.
    public static var hostName: String? {
        (SCDynamicStoreCopyLocalHostName(nil) as String?).map { "\($0).local" }
    }

    // MARK: Reading

    public func messages(with contact: UUID) -> [ChatMessage] { conversations[contact] ?? [] }
    /// Changes whenever a message is added, edited, or deleted.
    public func version(of contact: UUID) -> Int { versions[contact] ?? 0 }
    public func status(of contact: UUID) -> ContactStatus { statuses[contact] ?? .offline }
    /// Whether their version of the app can edit and delete messages. Nil while they are not connected.
    public func acceptsChanges(_ contact: UUID) -> Bool? {
        self.contact(contact)?.peerID.flatMap { links[$0]?.acceptsChanges }
    }
    public func progress(of message: UUID) -> Double? { progress[message] }

    /// Where a message's file is stored. Nil if there is no file or it has not arrived yet.
    public func fileURL(of message: ChatMessage, with contact: UUID) -> URL? {
        store.fileURL(of: message, contact: contact)
    }

    /// The positions in `messages(with:)` of those that match a filter. Searches in the background.
    public func search(_ filter: MessageFilter, in contact: UUID) async throws -> [Int] {
        let store = store
        return try await filter.matches(in: messages(with: contact)) { store.fileURL(of: $0, contact: contact) }
    }

    // MARK: Lifecycle

    public func start() {
        startListening()
        guard ticker == nil else { return }
        ticker = Task { [weak self, timing] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: timing.tick)
            }
        }
    }

    public func stop() {
        ticker?.cancel()
        ticker = nil
        listener?.cancel()
        listener = nil
        listeningPort = nil
        dialing.values.forEach { $0.link?.close() }
        links.values.forEach { $0.link.close() }
        echo?.close()
    }

    private func startListening() {
        listener?.cancel()
        listeningPort = nil
        listenerProblem = nil
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
            self.listener = listener
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                let port = listener?.port?.rawValue
                Task { @MainActor in
                    guard let self, let listener, self.listener === listener else { return }
                    self.listenerChanged(to: state, port: port)
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    guard let self else { return connection.cancel() }
                    self.accept(connection)
                }
            }
            listener.start(queue: DispatchQueue(label: "ShareThing.listener"))
        } catch {
            listenerFailed(error)
        }
    }

    private func listenerChanged(to state: NWListener.State, port: UInt16?) {
        switch state {
        case .ready:
            listeningPort = port
            listenerProblem = nil
        case .waiting(let error), .failed(let error):
            listenerFailed(error)
        default:
            break
        }
    }

    private func listenerFailed(_ error: Error) {
        listener?.cancel()
        listener = nil
        listeningPort = nil
        if case .posix(.EADDRINUSE)? = error as? NWError {
            listenerProblem = "Port \(port) is already used by another app. Choose another port in Settings."
        } else {
            listenerProblem = "ShareThing can't receive connections on port \(port): \(error.localizedDescription)"
        }
    }

    private func tick() {
        ticks += 1
        // Another app may have released the port.
        if listener == nil, ticks % 10 == 0 { startListening() }

        for contact in contacts {
            guard contact.peerID.map({ links[$0] == nil }) ?? true else { continue }
            let state = dialing[contact.id] ?? Dialing()
            if state.link == nil, ticks >= state.nextTick { dial(contact) }
        }

        let ping = ticks % timing.pingEvery == 0
        for link in links.values.map(\.link) + [echo].compactMap({ $0 }) {
            Task {
                if await link.idleTime > timing.idleLimit { return link.close() }
                if ping { await link.post(.ping) }
            }
        }
    }

    // MARK: Connecting

    private var profile: PeerLink.Profile {
        .init(identity: identity, name: displayName, hostName: Self.hostName, port: listeningPort ?? port)
    }

    private func dial(_ contact: Contact) {
        var state = dialing[contact.id] ?? Dialing()
        // If the address keeps failing, every other attempt uses the one they last connected from.
        let address = state.failures % 2 == 1 ? contact.lastSeen ?? contact.address : contact.address
        let link = PeerLink.dialing(address, profile: profile)
        state.link = link
        dialing[contact.id] = state

        Task {
            do {
                let remote = try await link.open(timeout: timing.connectTimeout)
                guard dialing[contact.id]?.link === link else { return link.close() }
                dialing[contact.id]?.link = nil
                try dialed(contact.id, link: link, remote: remote)
                dialing[contact.id]?.failures = 0
                await serve(link, remote: remote)
            } catch {
                link.close()
                guard dialing[contact.id] != nil, dialing[contact.id]?.link === link || dialing[contact.id]?.link == nil
                else { return }
                dialFailed(contact.id, error)
            }
        }
    }

    private func dialFailed(_ contact: UUID, _ error: Error) {
        var state = dialing[contact] ?? Dialing()
        state.link = nil
        state.nextTick = ticks + timing.retryTicks[min(state.failures, timing.retryTicks.count - 1)]
        state.failures += 1
        dialing[contact] = state
        // They may have connected to us in the meantime.
        if let peerID = self.contact(contact)?.peerID, links[peerID] != nil { return }
        if let error = error as? ShareError {
            statuses[contact] = .problem(error.message)
        } else {
            statuses[contact] = .offline
        }
    }

    /// Checks that a computer we dialed is the collaborator we meant to reach.
    private func dialed(_ id: UUID, link: PeerLink, remote: RemotePeer) throws {
        guard let index = contacts.firstIndex(where: { $0.id == id }) else { throw CancellationError() }
        if let expected = contacts[index].peerID {
            guard expected == remote.id else {
                throw ShareError("A different computer answered at \(contacts[index].address). Nothing was sent to it.")
            }
        } else {
            if let other = contacts.first(where: { $0.peerID == remote.id }) {
                throw ShareError("This is the same computer as \(other.name).")
            }
            contacts[index].peerID = remote.id
            blocked.remove(remote.id)
            requests.removeAll { $0.peerID == remote.id }
        }
        adopt(link, remote: remote)
    }

    private func accept(_ connection: NWConnection) {
        guard handshakes < 32 else { return connection.cancel() }
        handshakes += 1
        let link = PeerLink(connection: connection, role: .listener, profile: profile)
        Task {
            let remote = try? await link.open(timeout: timing.connectTimeout)
            handshakes -= 1
            guard let remote, ticker != nil else { return link.close() }
            // Only this Mac has the key behind its ID, so this is our own call.
            if remote.id == peerID { return await serveEcho(link) }

            if !contacts.contains(where: { $0.peerID == remote.id }) {
                if blocked.contains(remote.id) {
                    await link.post(.access(.declined))
                    // Give the answer time to arrive.
                    try? await Task.sleep(for: .seconds(1))
                    return link.close()
                }
                guard requests.contains(where: { $0.peerID == remote.id }) || requests.count < 20 else {
                    return link.close()
                }
                requests.removeAll { $0.peerID == remote.id }
                requests.append(Self.request(from: remote))
            }
            adopt(link, remote: remote)
            await serve(link, remote: remote)
        }
    }

    private static func lastSeen(_ remote: RemotePeer) -> PeerAddress? {
        guard let ip = remote.ipAddress, remote.port > 0 else { return nil }
        return PeerAddress(host: ip, port: remote.port)
    }

    private static func request(from remote: RemotePeer) -> ConnectionRequest {
        let port = remote.port > 0 ? remote.port : PeerAddress.defaultPort
        let named = remote.hostName.flatMap { PeerAddress($0) }.map { PeerAddress(host: $0.host, port: port) }
        let seen = lastSeen(remote)
        let name = remote.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return ConnectionRequest(
            peerID: remote.id, name: name.isEmpty ? "Unknown" : name,
            address: named ?? seen ?? PeerAddress(host: "unknown", port: port), lastSeen: seen)
    }

    /// Makes `link` the connection to this peer.
    private func adopt(_ link: PeerLink, remote: RemotePeer) {
        if let existing = links[remote.id]?.link {
            // Both sides may dial at once. Both keep the connection dialed by the lower ID,
            // so they agree. If the same side dialed twice, its first connection is dead.
            let preferred: Role = peerID < remote.id ? .dialer : .listener
            if existing.role != link.role, existing.role == preferred {
                link.close()
                // They connected before we knew them as this collaborator, so they still wait for an answer.
                if let contact = contacts.first(where: { $0.peerID == remote.id }) { welcome(contact) }
                return
            }
            drop(remote.id)
            existing.close()
        }
        links[remote.id] = ActiveLink(link: link, acceptsChanges: remote.acceptsChanges)
        if let index = contacts.firstIndex(where: { $0.peerID == remote.id }) {
            if let seen = Self.lastSeen(remote) { contacts[index].lastSeen = seen }
            statuses[contacts[index].id] = .awaitingApproval
            saveState()
            post(.access(.granted), on: link)
        } else {
            post(.access(.pending), on: link)
        }
    }

    private func serve(_ link: PeerLink, remote: RemotePeer) async {
        await link.run(delegate: self)
        outbox[ObjectIdentifier(link)] = nil
        guard links[remote.id]?.link === link else { return }
        drop(remote.id)
        if let contact = contacts.first(where: { $0.peerID == remote.id }) {
            if statuses[contact.id] != .declined { statuses[contact.id] = .offline }
            dialing[contact.id] = Dialing(nextTick: ticks + (statuses[contact.id] == .declined ? 60 : 1))
        }
    }

    private func serveEcho(_ link: PeerLink) async {
        echo?.close()
        echo = link
        post(.access(.granted), on: link)
        await link.run(delegate: self)
        outbox[ObjectIdentifier(link)] = nil
        if echo === link { echo = nil }
    }

    /// Forgets a connection and everything in progress on it.
    private func drop(_ peerID: String) {
        guard let active = links.removeValue(forKey: peerID) else { return }
        active.fileTask?.cancel()
        if let contact = contacts.first(where: { $0.peerID == peerID }) {
            for message in messages(with: contact.id) { progress[message.id] = nil }
        }
    }

    private func post(_ frame: Frame, on link: PeerLink) {
        // Tasks started on the main actor could reach the link out of order. Chain them instead.
        let previous = outbox[ObjectIdentifier(link)]
        outbox[ObjectIdentifier(link)] = Task {
            await previous?.value
            await link.post(frame)
        }
    }
    private var outbox: [ObjectIdentifier: Task<Void, Never>] = [:]

    // MARK: Collaborators

    private func contact(_ id: UUID) -> Contact? { contacts.first { $0.id == id } }

    @discardableResult
    public func addContact(name: String, address: PeerAddress) -> Contact {
        let contact = Contact(id: UUID(), name: name, address: address)
        contacts.append(contact)
        saveState()
        if ticker != nil { dial(contact) }
        return contact
    }

    public func updateContact(_ id: UUID, name: String, address: PeerAddress) {
        guard let index = contacts.firstIndex(where: { $0.id == id }) else { return }
        contacts[index].name = name
        if contacts[index].address != address {
            contacts[index].address = address
            dialing[id]?.link?.close()
            dialing[id] = nil
        }
        saveState()
    }

    /// Removes a collaborator, their messages, and their files from this Mac.
    public func removeContact(_ id: UUID) {
        guard let index = contacts.firstIndex(where: { $0.id == id }) else { return }
        if let peerID = contacts[index].peerID, let link = links[peerID]?.link {
            drop(peerID)
            link.close()
        }
        dialing[id]?.link?.close()
        dialing[id] = nil
        contacts.remove(at: index)
        conversations[id] = nil
        versions[id] = nil
        deletions[id] = nil
        statuses[id] = nil
        store.deleteConversation(id)
        saveState()
    }

    @discardableResult
    public func acceptRequest(_ peerID: String) -> Contact? {
        guard let index = requests.firstIndex(where: { $0.peerID == peerID }) else { return nil }
        let request = requests.remove(at: index)
        let contact = Contact(
            id: UUID(), name: request.name, address: request.address, peerID: peerID, lastSeen: request.lastSeen)
        contacts.append(contact)
        saveState()
        welcome(contact)
        return contact
    }

    /// Lets someone who is already connected exchange messages with us.
    private func welcome(_ contact: Contact) {
        guard let peerID = contact.peerID, let active = links[peerID] else { return }
        statuses[contact.id] = active.access == .granted ? .online : .awaitingApproval
        post(.access(.granted), on: active.link)
        flush(contact.id)
    }

    public func declineRequest(_ peerID: String) {
        requests.removeAll { $0.peerID == peerID }
        blocked.insert(peerID)
        saveState()
        if let link = links[peerID]?.link {
            drop(peerID)
            post(.access(.declined), on: link)
            Task {
                try? await Task.sleep(for: .seconds(1))
                link.close()
            }
        }
    }

    public func markRead(_ id: UUID) {
        guard let index = contacts.firstIndex(where: { $0.id == id }), contacts[index].hasUnread else { return }
        contacts[index].hasUnread = false
        saveState()
    }

    public func updateSettings(displayName: String, port: UInt16) {
        self.displayName = displayName
        let portChanged = port != self.port
        self.port = port
        saveState()
        if portChanged { startListening() }
    }

    private func saveState() {
        attempt {
            try store.save(SavedState(displayName: displayName, port: port, contacts: contacts, blocked: blocked))
        }
    }

    @discardableResult
    private func attempt(_ save: () throws -> Void) -> Bool {
        do {
            try save()
            return true
        } catch {
            notice = "ShareThing couldn't save to disk: \(error.localizedDescription)"
            return false
        }
    }

    // MARK: Sending

    public static let maximumTextBytes = 256 * 1024

    /// - Parameter message: The same new ID for everything that is sent together. Nil for a message of its own.
    public func sendText(_ text: String, to contact: UUID, in message: UUID? = nil) throws {
        try checkLength(text)
        send(.text(text), id: UUID(), to: contact, in: message)
    }

    public func sendFile(at source: URL, to contact: UUID, in message: UUID? = nil) async throws {
        let file = try await importFile(at: source, contact: contact)
        if let message, deletedMessages.contains(message) {
            discardFiles([file.id], contact: contact)
            return
        }
        send(.file(file.info), id: file.id, to: contact, in: message)
    }

    private func checkLength(_ text: String) throws {
        guard text.utf8.count <= Self.maximumTextBytes else {
            throw ShareError("This message is too long. Share it as a file instead.")
        }
    }

    private func importFile(at source: URL, contact: UUID) async throws -> (id: UUID, info: FileInfo) {
        let id = UUID()
        let store = store
        let (_, info) = try await Task.detached {
            try store.importFile(at: source, contact: contact, message: id)
        }.value
        return (id, info)
    }

    private func send(_ body: MessageBody, id: UUID, to contact: UUID, in message: UUID?) {
        guard self.contact(contact) != nil else { return }
        // What is sent together stays together, even if something arrives while a file is being copied.
        let others = message.map { parts(of: $0, with: contact) } ?? []
        let order = others.first?.order ?? (messages(with: contact).last?.order ?? 0) + 1
        let part = message.map { MessagePart(message: $0, index: others.last.map { ($0.part?.index ?? 0) + 1 } ?? 0) }
        guard record(
            ChatMessage(id: id, order: order, sentAt: Date(), isMine: true, body: body, state: .waiting, part: part),
            in: contact)
        else { return }
        flush(contact)
    }

    public func retry(_ message: UUID, with contact: UUID) {
        setState(.waiting, of: message, in: contact)
        if let peerID = self.contact(contact)?.peerID { links[peerID]?.offered[message] = nil }
        flush(contact)
    }

    // MARK: Editing and deleting

    /// Everything of mine that was sent together, in order. Empty if it was deleted.
    /// - Parameter message: A `ChatMessage.messageID`.
    public func parts(of message: UUID, with contact: UUID) -> [ChatMessage] {
        messages(with: contact).filter { $0.isMine && $0.messageID == message }
    }

    /// Changes a message that I sent, here and, as soon as they are connected, on their Mac.
    ///
    /// Changes nothing if it throws.
    /// - Parameters:
    ///   - text: The new text. Can be empty if there are files.
    ///   - removed: The IDs of files to delete from the message.
    ///   - added: Files to add to it.
    public func editMessage(
        _ message: UUID, with contact: UUID, text: String, removing removed: Set<UUID> = [], adding added: [URL] = []
    ) async throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try checkLength(text)
        var files: [(id: UUID, info: FileInfo)] = []
        do {
            for url in added { files.append(try await importFile(at: url, contact: contact)) }
            try applyEdit(of: message, with: contact, text: text, removing: removed, adding: files)
        } catch {
            discardFiles(files.map(\.id), contact: contact)
            throw error
        }
    }

    private func applyEdit(
        of message: UUID, with contact: UUID, text: String, removing removed: Set<UUID>,
        adding files: [(id: UUID, info: FileInfo)]
    ) throws {
        let old = parts(of: message, with: contact)
        guard let first = old.first, let last = old.last else { throw ShareError("This message was deleted.") }

        func part(_ body: MessageBody, id: UUID, index: Int) -> ChatMessage {
            ChatMessage(
                id: id, order: first.order, sentAt: first.sentAt, isMine: true, body: body, state: .waiting,
                part: MessagePart(message: message, index: index))
        }
        var new = old.filter { part in
            if case .text = part.body { return !text.isEmpty }
            return !removed.contains(part.id)
        }
        if !text.isEmpty {
            if let index = new.firstIndex(where: { if case .text = $0.body { true } else { false } }) {
                new[index].body = .text(text)
            } else {
                new.insert(part(.text(text), id: UUID(), index: (first.part?.index ?? 0) - 1), at: 0)
            }
        }
        for (offset, file) in files.enumerated() {
            new.append(part(.file(file.info), id: file.id, index: (last.part?.index ?? 0) + 1 + offset))
        }
        guard !new.isEmpty else { throw ShareError("A message can't be empty.") }
        guard new != old else { return }

        // The first part carries the mark that the message was edited.
        if new[0].state == .complete { new[0].hasEarlierDelivery = true }
        // If it is on its way, `offered` keeps the edit back until it has arrived.
        let isOnItsWay = new[0].state == .waiting
        new[0].state = .waiting
        new[0].revision = (new[0].revision ?? 0) + 1

        let gone = Set(old.map(\.id)).subtracting(new.map(\.id))
        guard replace(gone, with: new, in: contact, tellingThem: true) else {
            throw ShareError("The change couldn't be saved.")
        }
        if !isOnItsWay, let peerID = self.contact(contact)?.peerID { links[peerID]?.offered[new[0].id] = nil }
        flush(contact)
    }

    /// Deletes a message that I sent and its files, here and, as soon as they are connected, on their Mac.
    /// - Parameter message: A `ChatMessage.messageID`.
    public func deleteMessage(_ message: UUID, with contact: UUID) {
        let ids = Set(parts(of: message, with: contact).map(\.id))
        guard !ids.isEmpty, replace(ids, with: [], in: contact, tellingThem: true) else { return }
        deletedMessages.insert(message)
        flush(contact)
    }

    private func discardFiles(_ ids: [UUID], contact: UUID) {
        for id in ids { try? store.deleteFile(contact: contact, message: id) }
    }

    /// Deletes some messages and their files, and adds or changes others, all at once.
    /// - Parameter tellingThem: Whether the collaborator has to delete them too.
    private func replace(
        _ removed: Set<UUID>, with changed: [ChatMessage], in contact: UUID, tellingThem: Bool
    ) -> Bool {
        guard self.contact(contact) != nil else { return false }
        let known = deletions[contact] ?? []
        // First, so that nothing is forgotten if the app stops halfway.
        if tellingThem, !removed.isEmpty {
            guard attempt({ try store.saveDeletions(known.union(removed), of: contact) }) else { return false }
        }
        let replaced = removed.union(changed.map(\.id))
        let messages = (messages(with: contact).filter { !replaced.contains($0.id) } + changed)
            .sorted(by: ChatMessage.precedes)
        guard attempt({ try store.rewriteConversation(contact, with: messages) }) else {
            if tellingThem, !removed.isEmpty { try? store.saveDeletions(known, of: contact) }
            return false
        }
        conversations[contact] = messages
        versions[contact, default: 0] += 1
        if tellingThem { deletions[contact] = known.union(removed) }

        if let peerID = self.contact(contact)?.peerID, let active = links[peerID] {
            links[peerID]?.files.removeAll(where: removed.contains)
            if let sending = active.sending, removed.contains(sending) {
                links[peerID]?.sending = nil
                active.fileTask?.cancel()
            }
        }
        for id in removed {
            progress[id] = nil
            attempt { try store.deleteFile(contact: contact, message: id) }
        }
        return true
    }

    /// Sends every message, edit, and deletion that they don't have yet.
    private func flush(_ id: UUID) {
        guard let peerID = contact(id)?.peerID, let active = links[peerID], active.access == .granted else { return }
        if active.acceptsChanges {
            let deleted = (deletions[id] ?? []).subtracting(active.offeredDeletions)
            if !deleted.isEmpty {
                links[peerID]?.offeredDeletions.formUnion(deleted)
                post(.delete(Array(deleted)), on: active.link)
            }
        }
        for message in messages(with: id)
        where message.isMine && message.state == .waiting && active.offered[message.id] == nil {
            // An older version of the app would confirm an edit without making it. Wait until it is updated.
            if message.hasEarlierDelivery == true, !active.acceptsChanges { continue }
            links[peerID]?.offered[message.id] = message.revision ?? 0
            post(.message(WireMessage(
                id: message.id, order: message.order, sentAt: message.sentAt, body: message.body,
                part: message.part, revision: message.revision)), on: active.link)
        }
    }

    /// Sends the requested files over one connection, one after the other.
    private func sendNextFile(to contact: UUID, peerID: String) {
        guard let active = links[peerID], active.fileTask == nil, let id = active.files.first else { return }
        links[peerID]?.files.removeFirst()
        guard let message = messages(with: contact).first(where: { $0.id == id }),
              let url = fileURL(of: message, with: contact)
        else { return sendNextFile(to: contact, peerID: peerID) }

        let link = active.link
        progress[id] = 0
        links[peerID]?.sending = id
        links[peerID]?.fileTask = Task {
            do {
                try await link.sendFile(id, at: url) { [weak self] value in
                    guard let active = self?.links[peerID], active.link === link, active.sending == id else { return }
                    self?.progress[id] = value
                }
            } catch is CocoaError {
                setState(.failed("The file could not be read."), of: id, in: contact)
            } catch {
                // The connection ended. The file goes out again on the next one.
            }
            guard links[peerID]?.link === link else { return }
            links[peerID]?.fileTask = nil
            links[peerID]?.sending = nil
            sendNextFile(to: contact, peerID: peerID)
        }
    }

    // MARK: Conversations

    @discardableResult
    private func record(_ message: ChatMessage, in contact: UUID) -> Bool {
        guard attempt({ try store.append(message, to: contact) }) else { return false }
        var messages = messages(with: contact)
        // Almost always the end.
        let index = messages.lastIndex { ChatMessage.precedes($0, message) }.map { $0 + 1 } ?? 0
        messages.insert(message, at: index)
        conversations[contact] = messages
        versions[contact, default: 0] += 1
        return true
    }

    @discardableResult
    private func setState(_ state: ChatMessage.State, of id: UUID, in contact: UUID) -> Bool {
        guard let index = conversations[contact]?.firstIndex(where: { $0.id == id }),
              var message = conversations[contact]?[index] else { return false }
        progress[id] = nil
        guard message.state != state else { return true }
        message.state = state
        conversations[contact]?[index] = message
        return attempt { try store.append(message, to: contact) }
    }
}

// MARK: - Receiving

extension ShareNode: PeerLinkDelegate {
    /// The collaborator on the other end of a link. Nil if the link was replaced or they are not accepted.
    private func contact(on link: PeerLink) -> Contact? {
        if link === echo { return contacts.first { $0.peerID == peerID } }
        guard let peerID = links.first(where: { $0.value.link === link })?.key else { return nil }
        return contacts.first { $0.peerID == peerID }
    }

    /// The ID under which something received on `link` is stored. The echo of our own message needs one of
    /// its own, and always the same one, so that a repeated delivery is recognized.
    private func storedID(_ id: UUID, on link: PeerLink) -> UUID {
        guard link === echo else { return id }
        var bytes = id.uuid
        bytes.0 ^= 0xFF
        return UUID(uuid: bytes)
    }

    func link(_ link: PeerLink, received frame: Frame) -> URL? {
        if case .access(let access) = frame {
            // Remember this even before we accept them.
            guard let peerID = links.first(where: { $0.value.link === link })?.key else { return nil }
            links[peerID]?.access = access
        }
        guard let contact = contact(on: link), let peerID = contact.peerID else { return nil }

        switch frame {
        case .access(let access):
            switch access {
            case .granted: statuses[contact.id] = .online
            case .pending: statuses[contact.id] = .awaitingApproval
            case .declined: statuses[contact.id] = .declined
            }
            flush(contact.id)
        case .message(let message):
            return receive(message, from: contact, on: link)
        case .ack(let id):
            guard var message = mine(id, in: contact.id), let revision = links[peerID]?.offered[id] else { break }
            if revision >= message.revision ?? 0 {
                setState(.complete, of: id, in: contact.id)
            } else {
                // It was edited on its way. Now they can get the edit.
                message.hasEarlierDelivery = true
                guard replace([], with: [message], in: contact.id, tellingThem: false) else { break }
                progress[id] = nil
                links[peerID]?.offered[id] = nil
                flush(contact.id)
            }
        case .delete(let ids):
            // Only their own messages. Files go even without a message, in case the app stopped halfway earlier.
            let mine = Set(messages(with: contact.id).filter(\.isMine).map(\.id))
            let stored = Set(ids.map { storedID($0, on: link) }).subtracting(mine)
            guard replace(stored, with: [], in: contact.id, tellingThem: false) else { break }
            post(.deleted(ids), on: link)
            onDelete(stored)
        case .deleted(let ids):
            let left = (deletions[contact.id] ?? []).subtracting(ids)
            if attempt({ try store.saveDeletions(left, of: contact.id) }) { deletions[contact.id] = left }
        case .reject(let id, let reason):
            if mine(id, in: contact.id) != nil {
                setState(.failed(String(reason.prefix(200))), of: id, in: contact.id)
            }
        case .want(let id):
            guard let message = mine(id, in: contact.id), message.state == .waiting,
                  links[peerID]?.files.contains(id) == false else { break }
            links[peerID]?.files.append(id)
            sendNextFile(to: contact.id, peerID: peerID)
        case .ping, .fileEnd:
            break
        }
        return nil
    }

    private func mine(_ id: UUID, in contact: UUID) -> ChatMessage? {
        messages(with: contact).last { $0.id == id && $0.isMine }
    }

    private func receive(_ message: WireMessage, from contact: Contact, on link: PeerLink) -> URL? {
        let id = storedID(message.id, on: link)
        if var known = messages(with: contact.id).last(where: { $0.id == id }) {
            guard !known.isMine else { return nil }
            if let revision = message.revision, revision > known.revision ?? 0 {
                // Text can change. A file can only be deleted, but it can carry the mark that its message was edited.
                switch (known.body, message.body) {
                case (.text, .text): break
                case (.file, .file) where known.body == message.body: break
                default: return nil
                }
                known.body = message.body
                known.revision = revision
                guard replace([], with: [known], in: contact.id, tellingThem: false) else { return nil }
            }
            if known.state == .complete {
                post(.ack(message.id), on: link)
                return nil
            }
            guard known.body == message.body, case .file(let info) = known.body else { return nil }
            setState(.waiting, of: id, in: contact.id)
            return store.fileURL(contact: contact.id, message: id, name: info.name)
        }

        guard (0..<Int64(1) << 53).contains(message.order) else { return nil }
        var destination: URL?
        if case .file(let info) = message.body {
            guard info.size >= 0 else { return nil }
            destination = store.fileURL(contact: contact.id, message: id, name: info.name)
        }
        let part = message.part.map { MessagePart(message: storedID($0.message, on: link), index: $0.index) }
        var order = message.order
        if link === echo {
            // An echo comes after the original, which has the order it was sent with, and stays with its other parts.
            let messages = messages(with: contact.id)
            let other = messages.last { !$0.isMine && $0.messageID == part?.message }
            order = other?.order ?? (messages.last?.order ?? 0) + 1
        }
        // Text that was added to a message that is already here is an edit, not news.
        let isEdit = message.revision != nil
            && messages(with: contact.id).contains { !$0.isMine && $0.messageID == part?.message }
        let received = ChatMessage(
            id: id, order: order, sentAt: message.sentAt, isMine: false, body: message.body,
            state: destination == nil ? .complete : .waiting, part: part, revision: message.revision)
        // Without an acknowledgment they will send it again, so nothing is lost if saving fails.
        guard record(received, in: contact.id) else { return nil }
        if !isEdit, let index = contacts.firstIndex(where: { $0.id == contact.id }), !contacts[index].hasUnread {
            contacts[index].hasUnread = true
            saveState()
        }
        if destination == nil {
            post(.ack(message.id), on: link)
            if !isEdit { onReceive(received, contact) }
        }
        return destination
    }

    func link(_ link: PeerLink, file id: UUID, progress value: Double) {
        if contact(on: link) != nil { progress[storedID(id, on: link)] = value }
    }

    func link(_ link: PeerLink, finishedFile wireID: UUID) {
        let id = storedID(wireID, on: link)
        guard let contact = contact(on: link), setState(.complete, of: id, in: contact.id) else { return }
        post(.ack(wireID), on: link)
        if let message = messages(with: contact.id).last(where: { $0.id == id }) { onReceive(message, contact) }
    }

    func link(_ link: PeerLink, failedFile id: UUID, reason: String) {
        guard let contact = contact(on: link) else { return }
        setState(.failed(reason), of: storedID(id, on: link), in: contact.id)
    }
}
