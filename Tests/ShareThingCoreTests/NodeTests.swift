import CryptoKit
import Foundation
import Testing
@testable import ShareThingCore

@MainActor
func eventually(_ what: String, timeout: Duration = .seconds(20), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { throw ShareError("Timed out waiting for: \(what)") }
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// Real nodes, talking over real TCP connections on this machine.
@MainActor @Suite(.serialized) struct NodeTests {
    private func makeNode(_ name: String, folder: URL? = nil, port: UInt16 = 0) async throws -> ShareNode {
        var timing = ShareNode.Timing()
        timing.tick = .milliseconds(50)
        timing.retryTicks = [2]
        timing.idleLimit = .seconds(2)
        let node = try ShareNode(dataFolder: folder ?? temporaryFolder(), port: port, timing: timing)
        node.updateSettings(displayName: name, port: port)
        node.start()
        try await eventually("\(name) to listen") { node.listeningPort != nil }
        return node
    }

    private func address(of node: ShareNode) throws -> PeerAddress {
        PeerAddress(host: "127.0.0.1", port: try #require(node.listeningPort))
    }

    /// Ada adds Ben, and Ben accepts.
    private func connectedPair() async throws -> (ada: ShareNode, ben: ShareNode, toBen: UUID, toAda: UUID) {
        let (ada, ben) = (try await makeNode("Ada"), try await makeNode("Ben"))
        let toBen = ada.addContact(name: "Ben", address: try address(of: ben)).id
        try await eventually("a request") { !ben.requests.isEmpty }
        let toAda = try #require(ben.acceptRequest(ada.peerID)).id
        try await eventually("both online") { ada.status(of: toBen) == .online && ben.status(of: toAda) == .online }
        return (ada, ben, toBen, toAda)
    }

    private func texts(_ node: ShareNode, _ contact: UUID) -> [String] {
        node.messages(with: contact).map {
            switch $0.body {
            case .text(let text): text
            case .file(let info): "file:\(info.name)"
            }
        }
    }

    @Test func nothingArrivesBeforeTheRequestIsAccepted() async throws {
        let (ada, ben) = (try await makeNode("Ada"), try await makeNode("Ben"))
        defer { ada.stop(); ben.stop() }
        let toBen = ada.addContact(name: "Ben", address: try address(of: ben)).id
        try ada.sendText("hello", to: toBen)
        try await eventually("a request") { !ben.requests.isEmpty }
        #expect(ben.requests.map(\.name) == ["Ada"])
        try await eventually("Ada to wait") { ada.status(of: toBen) == .awaitingApproval }
        #expect(ben.contacts.isEmpty)
        #expect(ada.messages(with: toBen).map(\.state) == [.waiting])

        let toAda = try #require(ben.acceptRequest(ada.peerID)).id
        try await eventually("delivery") { ada.messages(with: toBen).map(\.state) == [.complete] }
        #expect(texts(ben, toAda) == ["hello"])
        #expect(ben.contacts[0].hasUnread)
    }

    @Test func aDeclinedRequestStaysDeclined() async throws {
        let (ada, ben) = (try await makeNode("Ada"), try await makeNode("Ben"))
        defer { ada.stop(); ben.stop() }
        let toBen = ada.addContact(name: "Ben", address: try address(of: ben)).id
        try await eventually("a request") { !ben.requests.isEmpty }
        ben.declineRequest(ada.peerID)
        try await eventually("Ada to hear") { ada.status(of: toBen) == .declined }
        // Trying again doesn't bother Ben.
        ada.removeContact(toBen)
        let again = ada.addContact(name: "Ben", address: try address(of: ben)).id
        try await eventually("Ada to hear again") { ada.status(of: again) == .declined }
        #expect(ben.requests.isEmpty)
        // Ben can still change his mind by adding Ada.
        let toAda = ben.addContact(name: "Ada", address: try address(of: ada)).id
        try await eventually("both online") { ada.status(of: again) == .online && ben.status(of: toAda) == .online }
    }

    @Test func reportsEachReceivedMessageOnce() async throws {
        let (ada, ben, toBen, _) = try await connectedPair()
        defer { ada.stop(); ben.stop() }
        var received: [String] = []
        ben.onReceive = { message, contact in
            #expect(contact.name == "Ada" && !message.isMine && message.state == .complete)
            switch message.body {
            case .text(let text): received.append(text)
            case .file(let info): received.append("file:\(info.name)")
            }
        }
        ada.onReceive = { _, _ in Issue.record("Ada received nothing") }
        let file = try temporaryFolder().appendingPathComponent("notes.txt")
        try Data("some notes".utf8).write(to: file)
        try ada.sendText("hello", to: toBen)
        try await ada.sendFile(at: file, to: toBen)
        try await eventually("delivery") {
            ada.messages(with: toBen).count == 2 && ada.messages(with: toBen).allSatisfy { $0.state == .complete }
        }
        #expect(received == ["hello", "file:notes.txt"])
    }

    @Test func bothSidesSeeTheSameConversation() async throws {
        let (ada, ben, toBen, toAda) = try await connectedPair()
        defer { ada.stop(); ben.stop() }
        // Sent at the same time, so they cross on the wire.
        for number in 1...30 {
            try ada.sendText("a\(number)", to: toBen)
            try ben.sendText("b\(number)", to: toAda)
            if number % 7 == 0 { try await Task.sleep(for: .milliseconds(5)) }
        }
        try await eventually("everything to arrive") {
            [ada.messages(with: toBen), ben.messages(with: toAda)].allSatisfy {
                $0.count == 60 && $0.allSatisfy { $0.state == .complete }
            }
        }
        #expect(texts(ada, toBen) == texts(ben, toAda))
        #expect(ada.messages(with: toBen).filter(\.isMine).count == 30)
    }

    @Test func worksWhenBothAddEachOther() async throws {
        let (ada, ben) = (try await makeNode("Ada"), try await makeNode("Ben"))
        defer { ada.stop(); ben.stop() }
        let toBen = ada.addContact(name: "Ben", address: try address(of: ben)).id
        let toAda = ben.addContact(name: "Ada", address: try address(of: ada)).id
        try ada.sendText("one", to: toBen)
        try ben.sendText("two", to: toAda)
        try await eventually("everything to arrive") {
            ada.messages(with: toBen).count == 2 && ben.messages(with: toAda).count == 2
        }
        #expect(texts(ada, toBen) == texts(ben, toAda))
        #expect(ada.requests.isEmpty && ben.requests.isEmpty)
        #expect(ada.contacts.count == 1 && ben.contacts.count == 1)
    }

    @Test func sendsFilesBothWaysAtOnce() async throws {
        let (ada, ben, toBen, toAda) = try await connectedPair()
        defer { ada.stop(); ben.stop() }
        // Large enough to fill the network buffers in both directions.
        let large = Data((0..<20_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) })
        let folder = try temporaryFolder()
        let (big, empty) = (folder.appendingPathComponent("big.bin"), folder.appendingPathComponent("empty.txt"))
        try large.write(to: big)
        try Data().write(to: empty)

        try await ada.sendFile(at: big, to: toBen)
        try await ada.sendFile(at: empty, to: toBen)
        try await ben.sendFile(at: big, to: toAda)
        try ada.sendText("while sending", to: toBen)
        try await eventually("everything to arrive", timeout: .seconds(60)) {
            [ada.messages(with: toBen), ben.messages(with: toAda)].allSatisfy {
                $0.count == 4 && $0.allSatisfy { $0.state == .complete }
            }
        }
        #expect(texts(ada, toBen) == texts(ben, toAda))
        for (node, contact) in [(ada, toBen), (ben, toAda)] {
            for message in node.messages(with: contact) {
                guard case .file(let info) = message.body else { continue }
                let url = try #require(node.fileURL(of: message, with: contact))
                #expect(try Data(contentsOf: url) == (info.name == "big.bin" ? large : Data()))
                let quarantine = try url.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
                #expect((quarantine != nil) == !message.isMine)
                #expect(node.progress(of: message.id) == nil)
            }
        }
    }

    @Test func sendsAFolderAsAZip() async throws {
        let (ada, ben, toBen, toAda) = try await connectedPair()
        defer { ada.stop(); ben.stop() }
        let folder = try temporaryFolder().appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent("a.txt"))
        try await ada.sendFile(at: folder, to: toBen)
        try await eventually("the zip") { ben.messages(with: toAda).first?.state == .complete }
        #expect(texts(ben, toAda) == ["file:Photos.zip"])
        let url = try #require(ben.fileURL(of: ben.messages(with: toAda)[0], with: toAda))
        #expect(try Data(contentsOf: url).prefix(2) == Data("PK".utf8))
    }

    @Test func deliversAfterBothSidesRestart() async throws {
        let (folderA, folderB) = (try temporaryFolder(), try temporaryFolder())
        var ada = try await makeNode("Ada", folder: folderA)
        var ben = try await makeNode("Ben", folder: folderB)
        let port = try #require(ben.listeningPort)
        let toBen = ada.addContact(name: "Ben", address: try address(of: ben)).id
        try await eventually("a request") { !ben.requests.isEmpty }
        let toAda = try #require(ben.acceptRequest(ada.peerID)).id
        try ada.sendText("first", to: toBen)
        try await eventually("delivery") { ada.messages(with: toBen).first?.state == .complete }

        ben.stop()
        try await eventually("Ben to go offline") { ada.status(of: toBen) == .offline }
        let file = try temporaryFolder().appendingPathComponent("note.txt")
        try Data("note".utf8).write(to: file)
        try ada.sendText("second", to: toBen)
        try await ada.sendFile(at: file, to: toBen)
        ada.stop()

        ada = try await makeNode("Ada", folder: folderA)
        ben = try await makeNode("Ben", folder: folderB, port: port)
        defer { ada.stop(); ben.stop() }
        try await eventually("the rest") {
            ben.messages(with: toAda).count == 3 && ben.messages(with: toAda).allSatisfy { $0.state == .complete }
                && ada.messages(with: toBen).allSatisfy { $0.state == .complete }
        }
        #expect(texts(ben, toAda) == ["first", "second", "file:note.txt"])
        #expect(texts(ada, toBen) == texts(ben, toAda))
    }

    private func isSettled(_ node: ShareNode, _ contact: UUID) -> Bool {
        node.messages(with: contact).allSatisfy { $0.state == .complete }
    }

    private func write(_ name: String, _ text: String) throws -> URL {
        let url = try temporaryFolder().appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// Ada sends a text with two files and then another text, and Ben has everything.
    private func sendWithFiles(_ ada: ShareNode, _ ben: ShareNode, _ toBen: UUID, _ toAda: UUID) async throws -> UUID {
        let message = UUID()
        try ada.sendText("look", to: toBen, in: message)
        try await ada.sendFile(at: try write("a.txt", "a"), to: toBen, in: message)
        try await ada.sendFile(at: try write("b.txt", "b"), to: toBen, in: message)
        try ada.sendText("after", to: toBen)
        try await eventually("delivery") {
            ben.messages(with: toAda).count == 4 && isSettled(ben, toAda) && isSettled(ada, toBen)
        }
        #expect(ada.parts(of: message, with: toBen).count == 3)
        return message
    }

    private func fileURL(_ name: String, _ node: ShareNode, _ contact: UUID) throws -> URL {
        let message = try #require(node.messages(with: contact).first {
            if case .file(let info) = $0.body { info.name == name } else { false }
        })
        return try #require(node.fileURL(of: message, with: contact))
    }

    @Test func editsAMessageOnBothSides() async throws {
        let (ada, ben, toBen, toAda) = try await connectedPair()
        defer { ada.stop(); ben.stop() }
        let message = try await sendWithFiles(ada, ben, toBen, toAda)
        let removed = try [fileURL("a.txt", ada, toBen), fileURL("a.txt", ben, toAda)]
        #expect(removed.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        ben.onReceive = { message, _ in
            if case .text = message.body { Issue.record("An edit is not a new message") }
        }

        let files = ada.parts(of: message, with: toBen)
        try await ada.editMessage(
            message, with: toBen, text: " look again\n", removing: [files[1].id], adding: [try write("c.txt", "c")])
        #expect(texts(ada, toBen) == ["look again", "file:b.txt", "file:c.txt", "after"])
        try await eventually("the edit") { texts(ben, toAda) == texts(ada, toBen) && isSettled(ben, toAda) }
        #expect(ben.messages(with: toAda).map(\.isEdited) == [true, false, false, false])
        #expect(ada.messages(with: toBen).map(\.isEdited) == [true, false, false, false])
        #expect(!removed.contains { FileManager.default.fileExists(atPath: $0.path) })
        #expect(try String(contentsOf: fileURL("c.txt", ben, toAda), encoding: .utf8) == "c")
        try await eventually("confirmation") { isSettled(ada, toBen) }

        // Without its text, the first file carries the mark. Text can come back.
        try await ada.editMessage(message, with: toBen, text: "")
        try await eventually("no text") { texts(ben, toAda) == ["file:b.txt", "file:c.txt", "after"] }
        try await eventually("the mark") { ben.messages(with: toAda)[0].isEdited }
        try await ada.editMessage(message, with: toBen, text: "back")
        try await eventually("new text") { texts(ben, toAda) == ["back", "file:b.txt", "file:c.txt", "after"] }
        #expect(texts(ada, toBen) == texts(ben, toAda))

        // Changing nothing leaves no trace, and nothing can't be sent.
        try await eventually("confirmation") { isSettled(ada, toBen) }
        let before = ada.messages(with: toBen)
        try await ada.editMessage(message, with: toBen, text: "back")
        await #expect(throws: ShareError.self) {
            try await ada.editMessage(message, with: toBen, text: " ", removing: Set(before.map(\.id)))
        }
        #expect(ada.messages(with: toBen) == before)
        // Ben can't change what Ada wrote.
        #expect(ben.parts(of: message, with: toAda).isEmpty)
        ben.deleteMessage(message, with: toAda)
        #expect(ben.messages(with: toAda).count == 4)
    }

    @Test func deletesAMessageAndItsFilesOnBothSides() async throws {
        let (ada, ben, toBen, toAda) = try await connectedPair()
        defer { ada.stop(); ben.stop() }
        let message = try await sendWithFiles(ada, ben, toBen, toAda)
        try ben.sendText("mine", to: toAda)
        try await eventually("a reply") { ada.messages(with: toBen).count == 5 }
        let files = try ["a.txt", "b.txt"].flatMap { [try fileURL($0, ada, toBen), try fileURL($0, ben, toAda)] }
        var deleted: Set<UUID> = []
        ben.onDelete = { deleted.formUnion($0) }
        let parts = Set(ada.parts(of: message, with: toBen).map(\.id))
        ada.deleteMessage(message, with: toBen)
        #expect(texts(ada, toBen) == ["after", "mine"])
        try await eventually("deletion") { texts(ben, toAda) == ["after", "mine"] }
        #expect(!files.contains { FileManager.default.fileExists(atPath: $0.path) })
        #expect(deleted == parts)
    }

    @Test func editsManyTimesWhileMessagesAreOnTheirWay() async throws {
        let (ada, ben, toBen, toAda) = try await connectedPair()
        defer { ada.stop(); ben.stop() }
        let large = try temporaryFolder().appendingPathComponent("big.bin")
        try Data(count: 20_000_000).write(to: large)
        let (kept, dropped) = (UUID(), UUID())
        try await ada.sendFile(at: large, to: toBen, in: kept)
        try await ada.sendFile(at: large, to: toBen, in: dropped)
        // Both files are still being sent.
        for number in 1...20 {
            try await ada.editMessage(kept, with: toBen, text: "version \(number)")
            if number == 10 { ada.deleteMessage(dropped, with: toBen) }
        }
        try await eventually("the last version", timeout: .seconds(60)) {
            texts(ben, toAda) == ["version 20", "file:big.bin"] && isSettled(ben, toAda) && isSettled(ada, toBen)
        }
        #expect(try Data(contentsOf: fileURL("big.bin", ben, toAda)).count == 20_000_000)
    }

    @Test func editsAndDeletesReachSomeoneWhoWasOffline() async throws {
        let (folderA, folderB) = (try temporaryFolder(), try temporaryFolder())
        var ada = try await makeNode("Ada", folder: folderA)
        var ben = try await makeNode("Ben", folder: folderB)
        let port = try #require(ben.listeningPort)
        let toBen = ada.addContact(name: "Ben", address: try address(of: ben)).id
        try await eventually("a request") { !ben.requests.isEmpty }
        let toAda = try #require(ben.acceptRequest(ada.peerID)).id
        let message = try await sendWithFiles(ada, ben, toBen, toAda)
        try ada.sendText("oops", to: toBen)
        try await eventually("delivery") { ben.messages(with: toAda).count == 5 && isSettled(ada, toBen) }
        let files = try ["a.txt", "b.txt"].map { try fileURL($0, ben, toAda) }

        ben.stop()
        try await eventually("Ben to go offline") { ada.status(of: toBen) == .offline }
        try await ada.editMessage(
            message, with: toBen, text: "changed", removing: [ada.parts(of: message, with: toBen)[1].id])
        ada.deleteMessage(try #require(ada.messages(with: toBen).last).messageID, with: toBen)
        let edited = ada.messages(with: toBen)[0]
        #expect(edited.state == .waiting && edited.hasEarlierDelivery == true)
        // Written and changed before Ben ever saw it.
        try ada.sendText("draft", to: toBen)
        try await ada.editMessage(try #require(ada.messages(with: toBen).last).messageID, with: toBen, text: "final")
        ada.stop()

        // Both apps start again, so everything has to come from disk.
        ada = try await makeNode("Ada", folder: folderA)
        ben = try await makeNode("Ben", folder: folderB, port: port)
        defer { ada.stop(); ben.stop() }
        try await eventually("the changes") {
            texts(ben, toAda) == ["changed", "file:b.txt", "after", "final"] && isSettled(ada, toBen)
        }
        #expect(texts(ada, toBen) == texts(ben, toAda))
        #expect(files.map { FileManager.default.fileExists(atPath: $0.path) } == [false, true])
        let store = try Store(root: folderA)
        try await eventually("confirmation") { (try? store.loadDeletions(toBen)) == [] }
    }

    @Test func refusesADifferentComputerAtAKnownAddress() async throws {
        let (ada, ben, toBen, _) = try await connectedPair()
        defer { ada.stop() }
        let port = try #require(ben.listeningPort)
        ben.stop()
        try await eventually("Ben to go offline") { ada.status(of: toBen) == .offline }
        let eve = try await makeNode("Eve", port: port)
        defer { eve.stop() }
        try ada.sendText("secret", to: toBen)
        try await eventually("a problem") {
            if case .problem = ada.status(of: toBen) { true } else { false }
        }
        #expect(ada.messages(with: toBen).map(\.state) == [.waiting])
    }

    @Test func echoesMessagesAndFilesWhenAddingYourself() async throws {
        let folder = try temporaryFolder()
        var ada = try await makeNode("Ada", folder: folder)
        let port = try #require(ada.listeningPort)
        let address = try #require(PeerAddress("localhost:\(port)"))
        let me = ada.addContact(name: "Me", address: address).id
        try await eventually("a connection") { ada.status(of: me) == .online }
        #expect(ada.requests.isEmpty)

        let file = try temporaryFolder().appendingPathComponent("big.bin")
        let contents = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        try contents.write(to: file)
        try ada.sendText("one", to: me)
        try await ada.sendFile(at: file, to: me)
        try await eventually("the echoes") {
            ada.messages(with: me).count == 4 && ada.messages(with: me).allSatisfy { $0.state == .complete }
        }
        let messages = ada.messages(with: me)
        for body in [MessageBody.text("one"), .file(FileInfo(name: "big.bin", size: 3_000_000))] {
            // The original, then its echo.
            #expect(messages.filter { $0.body == body }.map(\.isMine) == [true, false])
        }
        for message in messages {
            guard case .file = message.body else { continue }
            let url = try #require(ada.fileURL(of: message, with: me))
            #expect(try Data(contentsOf: url) == contents)
        }

        // It stays connected for longer than a silent connection is allowed to, and works after a restart.
        try await Task.sleep(for: .seconds(3))
        #expect(ada.status(of: me) == .online)
        ada.stop()
        ada = try await makeNode("Ada", folder: folder, port: port)
        defer { ada.stop() }
        try ada.sendText("two", to: me)
        try await eventually("another echo") { ada.messages(with: me).count == 6 }
        #expect(ada.contacts.count == 1)

        // Edits and deletions reach the echo too.
        let sent = try #require(ada.messages(with: me).last { $0.isMine })
        try await ada.editMessage(sent.messageID, with: me, text: "three", adding: [file])
        try await eventually("the edited echo") {
            texts(ada, me).suffix(4) == ["three", "file:big.bin", "three", "file:big.bin"]
        }
        ada.deleteMessage(sent.messageID, with: me)
        try await eventually("the echo to go") { ada.messages(with: me).count == 4 }
    }

    @Test func reportsAPortInUse() async throws {
        let ada = try await makeNode("Ada")
        defer { ada.stop() }
        let ben = try ShareNode(dataFolder: temporaryFolder(), port: ada.listeningPort)
        ben.start()
        defer { ben.stop() }
        try await eventually("a problem") { ben.listenerProblem != nil }
        #expect(ben.listenerProblem?.contains("already used") == true)
    }
}
