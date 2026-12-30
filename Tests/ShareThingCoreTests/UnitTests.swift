import CryptoKit
import Foundation
import Testing
@testable import ShareThingCore

func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ShareThingTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite struct PeerAddressTests {
    @Test(arguments: [
        ("mycomputer.local", "mycomputer.local", 9999),
        ("  mycomputer.local. ", "mycomputer.local", 9999),
        ("mycomputer.local:8888", "mycomputer.local", 8888),
        ("192.168.1.20", "192.168.1.20", 9999),
        ("192.168.1.20:1234", "192.168.1.20", 1234),
        ("fe80::1", "fe80::1", 9999),
        ("[fe80::1]:1234", "fe80::1", 1234),
    ] as [(String, String, UInt16)])
    func accepts(text: String, host: String, port: UInt16) throws {
        let address = try #require(PeerAddress(text))
        #expect(address == PeerAddress(host: host, port: port))
        #expect(PeerAddress(address.description) == address)
    }

    @Test(arguments: [
        "", " ", "my computer.local", "192.168.1", "192.168.1.300", "host:0", "host:70000", "host:abc",
        "http://host", "a..b", "[fe80::1", "[host]:80", "1:2:3",
    ])
    func rejects(text: String) {
        #expect(PeerAddress(text) == nil)
    }
}

@Suite struct SecureChannelTests {
    private func pair(tamper: Bool = false) throws -> (SecureChannel, SecureChannel) {
        let (a, b) = (Curve25519.KeyAgreement.PrivateKey(), Curve25519.KeyAgreement.PrivateKey())
        let (helloA, helloB) = (Data("a".utf8), Data("b".utf8))
        return (
            try SecureChannel(role: .dialer, ephemeral: a, theirEphemeral: b.publicKey.rawRepresentation, mine: helloA, theirs: helloB),
            try SecureChannel(role: .listener, ephemeral: b, theirEphemeral: a.publicKey.rawRepresentation, mine: helloB,
                              theirs: tamper ? Data("x".utf8) : helloA)
        )
    }

    @Test func carriesMessagesBothWays() throws {
        var (a, b) = try pair()
        for text in ["one", "two", ""] {
            #expect(try b.open(a.seal(Data(text.utf8))) == Data(text.utf8))
            #expect(try a.open(b.seal(Data(text.utf8))) == Data(text.utf8))
        }
    }

    @Test func rejectsChangedReplayedAndReflectedData() throws {
        var (a, b) = try pair()
        let sealed = try a.seal(Data("hello".utf8))
        var changed = sealed
        changed[0] ^= 1
        #expect(throws: (any Error).self) { try b.open(changed) }
        #expect(throws: (any Error).self) { try a.open(sealed) }
        #expect(try b.open(sealed) == Data("hello".utf8))
        #expect(throws: (any Error).self) { try b.open(sealed) }
    }

    @Test func signatureCoversTheHandshakeAndRole() throws {
        let identity = Identity()
        let key = identity.key.publicKey.rawRepresentation
        let (a, b) = try pair()
        let signature = try a.signature(by: identity)
        #expect(b.isValid(signature: signature, from: key))
        #expect(!b.isValid(signature: signature, from: Identity().key.publicKey.rawRepresentation))
        #expect(!a.isValid(signature: signature, from: key))
        #expect(try !pair(tamper: true).1.isValid(signature: signature, from: key))
    }
}

@Suite struct StoreTests {
    private func message(_ order: Int64, _ text: String = "hi", state: ChatMessage.State = .waiting) -> ChatMessage {
        ChatMessage(id: UUID(), order: order, sentAt: Date(), isMine: true, body: .text(text), state: state)
    }

    @Test func keepsTheLatestVersionOfEachMessageInOrder() throws {
        let store = try Store(root: temporaryFolder())
        let contact = UUID()
        var (first, second) = (message(1), message(2))
        try store.append(second, to: contact)
        try store.append(first, to: contact)
        first.state = .complete
        second.state = .failed("No")
        try store.append(first, to: contact)
        try store.append(second, to: contact)
        #expect(try store.loadConversation(contact) == [first, second])
        // Loading compacts the log. It must still say the same.
        #expect(try store.loadConversation(contact) == [first, second])
    }

    @Test func survivesAHalfWrittenLine() throws {
        let store = try Store(root: temporaryFolder())
        let contact = UUID()
        let (first, second) = (message(1), message(2))
        try store.append(first, to: contact)
        let log = store.root.appendingPathComponent("conversations/\(contact.uuidString).jsonl")
        try (Data(contentsOf: log) + Data("{\"id\":".utf8)).write(to: log)
        #expect(try store.loadConversation(contact) == [first])
        try store.append(second, to: contact)
        #expect(try store.loadConversation(contact) == [first, second])
    }

    @Test func forgetsDeletedTextAndRemembersDeletions() throws {
        let store = try Store(root: temporaryFolder())
        let contact = UUID()
        let (kept, deleted) = (message(1, "kept"), message(2, "secret"))
        try store.append(kept, to: contact)
        try store.append(deleted, to: contact)
        try store.saveDeletions([deleted.id], of: contact)
        try store.rewriteConversation(contact, with: [kept])
        let log = store.root.appendingPathComponent("conversations/\(contact.uuidString).jsonl")
        #expect(try !String(contentsOf: log, encoding: .utf8).contains("secret"))
        #expect(try store.loadConversation(contact) == [kept])
        #expect(try store.loadDeletions(contact) == [deleted.id])
        #expect(try store.loadDeletions(UUID()) == [])
        store.deleteConversation(contact)
        #expect(try store.loadDeletions(contact) == [])
    }

    /// What versions before editing saved and sent.
    @Test func readsMessagesFromEarlierVersions() throws {
        let id = "99999999-2222-3333-4444-555555555555"
        let saved = #"{"id":"\#(id)","order":3,"sentAt":788000000,"isMine":true,"body":{"text":{"_0":"Hi"}},"state":{"waiting":{}}}"#
        let message = try JSONDecoder().decode(ChatMessage.self, from: Data(saved.utf8))
        #expect(message.body == .text("Hi") && !message.isEdited && message.messageID == message.id)
        let sent = #"{"message":{"_0":{"id":"\#(id)","order":3,"sentAt":788000000,"body":{"text":{"_0":"Hi"}}}}}"#
        guard case .message(let wire) = try JSONDecoder().decode(Frame.self, from: Data(sent.utf8)) else {
            Issue.record("Not a message")
            return
        }
        #expect(wire.body == .text("Hi") && wire.revision == nil && wire.part == nil)
        let introduction = #"{"signature":"","name":"Ben","port":9999}"#
        #expect(try JSONDecoder().decode(Introduction.self, from: Data(introduction.utf8)).features == nil)
    }

    @Test func identityPersistsAndIsPrivate() throws {
        let store = try Store(root: temporaryFolder())
        let identity = try store.loadIdentity()
        #expect(try store.loadIdentity().peerID == identity.peerID)
        let path = store.root.appendingPathComponent("identity.key").path
        #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
    }

    @Test(arguments: [
        ("report.pdf", "report.pdf"), ("../../etc/passwd", "_.._etc_passwd"), ("..", "file"), ("", "file"),
        (".bashrc", "bashrc"), ("a\u{0}b\n", "a_b_"), ("été 1.txt", "été 1.txt"),
    ])
    func makesNamesSafe(name: String, expected: String) {
        #expect(Store.safeFileName(name) == expected)
    }

    @Test func shortensLongNamesButKeepsTheExtension() {
        let name = Store.safeFileName(String(repeating: "é", count: 300) + ".txt")
        #expect(name.utf8.count <= 240)
        #expect(name.hasSuffix(".txt"))
        #expect(Store.safeFileName(name) == name)
    }
}

@Suite struct MessageFilterTests {
    private func message(_ body: MessageBody) -> ChatMessage {
        ChatMessage(id: UUID(), order: 1, sentAt: Date(), isMine: true, body: body, state: .complete)
    }

    private func file(_ name: String) -> ChatMessage { message(.file(FileInfo(name: name, size: 1))) }

    @Test func findsTextAndFileNamesInAnyCase() async throws {
        let messages = [message(.text("The Budget is done")), file("BUDGET.xlsx"), message(.text("Lunch?")), file("a.png")]
        #expect(try await MessageFilter(text: " budget ").matches(in: messages) { _ in nil } == [0, 1])
        #expect(try await MessageFilter(text: "budget", kinds: [.document]).matches(in: messages) { _ in nil } == [1])
        #expect(try await MessageFilter(kinds: [.document, .image]).matches(in: messages) { _ in nil } == [1, 3])
        #expect(try await MessageFilter(kinds: [.noAttachment]).matches(in: messages) { _ in nil } == [0, 2])
        #expect(try await MessageFilter(kinds: [.noAttachment, .image]).matches(in: messages) { _ in nil } == [0, 2, 3])
        #expect(MessageFilter(text: "  ").isEmpty)
    }

    @Test func ignoresTextUnderThreeCharacters() async throws {
        let messages = [message(.text("The Budget is done")), file("notes.md")]
        #expect(MessageFilter(text: " bu ").isEmpty)
        #expect(MessageFilter(text: " bu ").isTextTooShort)
        #expect(!MessageFilter(text: "bud").isEmpty)
        #expect(!MessageFilter(text: "").isTextTooShort)
        #expect(try await MessageFilter(text: "bu", kinds: [.markdown]).matches(in: messages) { _ in nil } == [1])
        #expect(MessageFilter(text: "bu", kinds: [.markdown]).applied == MessageFilter(kinds: [.markdown]))
    }

    @Test func findsEveryPlaceToHighlight() {
        let text = "Été, ÉTÉ 👩‍👩‍👧 été."
        #expect(MessageFilter.ranges(of: "été", in: text).map { String(text[$0]) } == ["Été", "ÉTÉ", "été"])
        #expect(MessageFilter.ranges(of: "", in: text).isEmpty)
        #expect(MessageFilter.ranges(of: "aa", in: "aaaaa").count == 2)
    }

    @Test(arguments: [
        ("a.png", [.image]), ("a.HEIC", [.image]), ("a.svg", [.image]), ("a.gif", [.image, .gif]), ("a.pdf", [.pdf]),
        ("a.mov", [.movie]), ("a.mkv", [.movie]), ("a.mp3", [.audio]), ("a.ts", [.code]), ("a.py", [.code]),
        ("a.json", [.code]), ("Makefile", [.code]), ("a.md", [.markdown]), ("a.txt", [.plaintext]),
        ("a.docx", [.document]), ("a.csv", [.document]), ("a.zip", [.archive]), ("a.unknown", nil), ("LICENSE", nil),
    ] as [(String, Set<ContentKind>?)])
    func knowsKindsOfFiles(name: String, expected: Set<ContentKind>?) {
        #expect(ContentKind.kinds(ofFileNamed: name) == expected)
    }

    @Test func looksInsideFilesWithUnknownNames() async throws {
        let folder = try temporaryFolder()
        try Data("Permission is granted".utf8).write(to: folder.appendingPathComponent("LICENSE"))
        try Data([0, 1, 2, 0xFF]).write(to: folder.appendingPathComponent("a.unknown"))
        let messages = [file("LICENSE"), file("a.unknown"), message(.text("LICENSE"))]
        let url: @Sendable (ChatMessage) -> URL? = {
            if case .file(let info) = $0.body { folder.appendingPathComponent(info.name) } else { nil }
        }
        #expect(try await MessageFilter(kinds: [.plaintext]).matches(in: messages, fileURL: url) == [0])
        #expect(try await MessageFilter(kinds: [.binary]).matches(in: messages, fileURL: url) == [1])
    }

    @Test(arguments: [
        ("See https://example.com.", true), ("example.com/a is up", true), ("Done. Next one: lunch", false),
        ("Write to me@example.com", false), ("v1.2", false),
    ])
    func findsWebAddresses(text: String, expected: Bool) async throws {
        let found = try await MessageFilter(kinds: [.link]).matches(in: [message(.text(text))]) { _ in nil }
        #expect(found == (expected ? [0] : []))
    }
}

@Suite struct FilePreviewTests {
    private func file(_ name: String, _ data: Data) throws -> URL {
        let url = try temporaryFolder().appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    @Test(arguments: ["a.json", "a.md", "a.py", "a.js", "a.ts", "a.swift", "Makefile", "a.unknown"])
    func showsTheFirstLinesOfText(name: String) async throws {
        let text = (1...20).map { "line \($0)" }.joined(separator: "\n")
        guard case .text(let excerpt) = await FilePreview.load(try file(name, Data(text.utf8))) else {
            Issue.record("No text preview")
            return
        }
        #expect(excerpt == "line 1\nline 2\nline 3\nline 4\nline 5\nline 6")
    }

    @Test func handlesACharacterCutInHalf() throws {
        // 4096 is not a multiple of 3, so the read ends inside a character.
        let url = try file("a.txt", Data(String(repeating: "あ", count: 3000).utf8))
        #expect(FilePreview.firstLines(of: url)?.hasPrefix("ああ") == true)
    }

    @Test(arguments: ["a.zip", "a.bin", "a.png", "a.mp4", "a.pdf"])
    func showsOnlyAnIconForUnreadableFiles(name: String) async throws {
        guard case .none = await FilePreview.load(try file(name, Data([0, 1, 2, 0xFF, 0xFE, 0]))) else {
            Issue.record("Unexpected preview")
            return
        }
    }
}
