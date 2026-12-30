import AppKit
import AVFoundation
import SwiftUI
import Testing
import UserNotifications
@testable import ShareThing
@testable import ShareThingCore

/// Shows the real window with two connected nodes, and saves pictures of it to $SCREENSHOTS.
@MainActor @Suite(.serialized) struct WindowTests {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ShareThingUI-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw ShareError("Timed out waiting for: \(what)")
    }

    private func show(_ view: some View, dark: Bool = false) -> NSWindow {
        NSApplication.shared.setActivationPolicy(.accessory)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = NSHostingView(rootView: view
            .font(.lexend()).foregroundStyle(.ink).background(.paper))
        window.orderFrontRegardless()
        return window
    }

    /// The color of the window near its top left corner, where nothing is drawn.
    private func background(of window: NSWindow) throws -> NSColor {
        let view = try #require(window.contentView)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return try #require(bitmap.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
    }

    private func capture(_ window: NSWindow, as name: String) throws {
        let view = try #require(window.contentView)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        guard let folder = ProcessInfo.processInfo.environment["SCREENSHOTS"] else { return }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
    }

    private func list(in window: NSWindow) throws -> MessageListView {
        try #require(scrollViews(in: window.contentView!).compactMap { $0 as? MessageListView }.first)
    }

    /// How far a message's bottom edge is above the bottom of the visible part.
    private func place(of message: UUID, in list: MessageListView) throws -> CGFloat {
        try #require(list.rowFrames[message]).minY - list.contentView.bounds.minY
    }

    /// Checks that rows cover the visible part without gaps or overlaps, and that few have a view.
    private func expectFilled(_ list: MessageListView, _ comment: Comment, isFull: Bool = true) {
        let (visible, frames) = (list.contentView.bounds, list.rowFrames.values.sorted { ($0.minY, $0.maxY) < ($1.minY, $1.maxY) })
        let height = visible.height
        #expect((frames.first?.minY ?? .infinity) <= max(16, visible.minY), comment)
        if isFull { #expect((frames.last?.maxY ?? 0) >= visible.maxY - 16, comment) }
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.maxY == $1.minY }, comment)
        #expect((frames.last?.maxY ?? 0) - (frames.first?.minY ?? 0) < 5 * height, comment)
    }

    /// A node with one collaborator and a long conversation that was saved earlier.
    private func makeLongConversation(_ count: Int) throws -> (node: ShareNode, contact: UUID) {
        let folder = try temporaryFolder()
        let contact = try ShareNode(dataFolder: folder, port: 0)
            .addContact(name: "Ben", address: PeerAddress(host: "127.0.0.1", port: 1)).id
        let names = ["Sketch.png", "party.gif", "Report.pdf", "main.swift", "notes.md", "todo.txt", "song.mp3", "data.xyz"]
        let encoder = JSONEncoder()
        var log = Data()
        let start = Date(timeIntervalSinceNow: -Double(count) * 60)
        for index in 0..<count {
            let body: MessageBody = switch index {
            case _ where index % 25 == 7: .file(FileInfo(name: names[index / 25 % names.count], size: 1000))
            case _ where index % 50 == 3: .text("Workshop plan \(index) is at https://example.com/\(index)")
            case _ where index % 10 == 0: .text(String(repeating: "Message \(index) goes on for a while. ", count: 12))
            default: .text("Message \(index)")
            }
            log += try encoder.encode(ChatMessage(
                id: UUID(), order: Int64(index + 1), sentAt: start.addingTimeInterval(Double(index) * 60),
                isMine: index / 3 % 2 == 0, body: body, state: .complete)) + Data("\n".utf8)
        }
        try log.write(to: folder.appendingPathComponent("conversations/\(contact.uuidString).jsonl"))
        let clock = ContinuousClock()
        var node: ShareNode?
        let time = try clock.measure { node = try ShareNode(dataFolder: folder, port: 0) }
        print("TIMING opening \(count) saved messages: \(time)")
        return (try #require(node), contact)
    }

    /// Nothing else happens in a saved conversation with someone who is offline, so only the previews
    /// themselves can make room for themselves.
    @Test func makesRoomForPreviewsInASavedConversation() async throws {
        try registerFonts()
        let files = try await makeFiles()
        let folder = try temporaryFolder()
        var contacts: [UUID] = []
        do {
            let node = try ShareNode(dataFolder: folder, port: 0)
            for name in ["Atticus", "Violet"] {
                let contact = node.addContact(name: name, address: PeerAddress(host: "127.0.0.1", port: 1)).id
                contacts.append(contact)
                try node.sendText("hello there", to: contact)
                try await node.sendFile(at: files.image, to: contact)
                try node.sendText("hi!", to: contact)
                try await node.sendFile(at: files.video, to: contact)
                try await node.sendFile(at: files.code, to: contact)
            }
        }
        let node = try ShareNode(dataFolder: folder, port: 0)
        let session = Session(node: node)
        let window = show(ContentView(node: node, session: session))
        defer { window.close() }
        for (index, contact) in contacts.enumerated() {
            session.selection = contact
            try await Task.sleep(for: .seconds(2))
            let list = try list(in: window)
            try capture(window, as: "12-saved-\(index)")
            for message in node.messages(with: contact) {
                let height = try #require(list.rowFrames[message.id]).height
                if case .file(let info) = message.body { #expect(height > 140, "\(info.name)") }
            }
            expectFilled(list, "with previews", isFull: false)
        }
    }

    @Test func scrollsAndFiltersALongConversation() async throws {
        try registerFonts()
        let (node, contact) = try makeLongConversation(20_000)
        let messages = node.messages(with: contact)
        let session = Session(node: node)
        let clock = ContinuousClock()
        var shown: NSWindow?
        let opening = clock.measure {
            shown = show(ContentView(node: node, session: session))
            shown?.contentView?.layoutSubtreeIfNeeded()
        }
        print("TIMING showing the window: \(opening)")
        let window = try #require(shown)
        defer { window.close() }
        try await Task.sleep(for: .seconds(1))
        let list = try list(in: window)
        let height = list.contentView.bounds.height

        // It starts at the end, with at most three window heights loaded.
        #expect(try place(of: messages.last!.id, in: list) == 16)
        #expect(list.documentView!.frame.height <= 3 * height)
        expectFilled(list, "at the start")
        try capture(window, as: "6-long")

        // Scrolling up loads older messages without moving what is there.
        var slowest = Duration.zero
        for step in 0..<200 {
            let before = list.rowFrames
            let y = list.contentView.bounds.minY + 150
            slowest = max(slowest, clock.measure { list.contentView.scroll(to: NSPoint(x: 0, y: y)) })
            #expect(list.contentView.bounds.minY == y)
            #expect(list.rowFrames.allSatisfy { before[$0.key].map { [now = $0.value] old in old == now } ?? true })
            expectFilled(list, "after step \(step) up")
            if step % 20 == 0 { try await Task.sleep(for: .milliseconds(20)) }
        }
        print("TIMING slowest of 200 scroll steps: \(slowest), rows with a view: \(list.rowFrames.count)")
        try await Task.sleep(for: .milliseconds(300))
        expectFilled(list, "after settling")
        try capture(window, as: "7-long-scrolled-up")

        // Changing the width measures again and keeps the place.
        let lowest = try #require(list.rowFrames.filter { $0.value.minY >= list.contentView.bounds.minY }
            .min { $0.value.minY < $1.value.minY }?.key)
        window.setContentSize(NSSize(width: 500, height: 900))
        try await Task.sleep(for: .milliseconds(500))
        #expect(abs(try place(of: lowest, in: list)) < 200)
        expectFilled(list, "after a new width")
        window.setContentSize(NSSize(width: 760, height: 900))
        try await Task.sleep(for: .milliseconds(500))

        // Halfway down, and then to the end.
        list.contentView.scroll(to: NSPoint(x: 0, y: list.contentView.bounds.minY / 2))
        expectFilled(list, "halfway down")
        try node.sendText("A new message", to: contact)
        try await eventually("the end") { list.contentView.bounds.minY == 0 }
        try await Task.sleep(for: .milliseconds(300))
        expectFilled(list, "after sending")
        #expect(try place(of: node.messages(with: contact).last!.id, in: list) == 16)

        // The filter bar is hidden until the button is clicked. Then typing goes to it.
        #expect(window.firstResponder is MessageTextView)
        let fullHeight = list.contentView.bounds.height
        session.isFilterBarShown = true
        try await Task.sleep(for: .milliseconds(500))
        #expect(list.contentView.bounds.height < fullHeight - 60)
        #expect(!(window.firstResponder is MessageTextView))
        #expect(try place(of: node.messages(with: contact).last!.id, in: list) == 16)
        expectFilled(list, "above the filter bar")

        // A filter finds messages that were never loaded.
        func matches(_ filter: MessageFilter) async throws -> [Int] {
            let time = clock.now
            let found = try await node.search(filter, in: contact)
            print("TIMING filter \(filter.text) \(filter.kinds.map(\.rawValue)): \(clock.now - time)")
            return found
        }
        let early = MessageFilter(text: "message 12")
        let expected = try await matches(early).map { node.messages(with: contact)[$0].id }
        session.filter = early
        try await eventually("results") { list.rowFrames[expected.last!] != nil && list.contentView.bounds.minY == 0 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(list.rowFrames.keys.allSatisfy(Set(expected).contains))
        expectFilled(list, "while filtering")
        try capture(window, as: "8-filter-text")
        #expect(try background(of: window).brightnessComponent > 0.95)
        window.appearance = NSAppearance(named: .darkAqua)
        try await Task.sleep(for: .milliseconds(500))
        #expect(try background(of: window).brightnessComponent < 0.05)
        try capture(window, as: "14-dark-filter-text")
        window.appearance = NSAppearance(named: .aqua)

        session.filter = MessageFilter(kinds: [.link])
        try await Task.sleep(for: .seconds(1))
        try capture(window, as: "9-filter-links")
        _ = try await matches(session.filter)

        session.filter = MessageFilter(text: "Rep", kinds: [.pdf, .gif])
        try await Task.sleep(for: .seconds(1))
        let files = Set(try await matches(session.filter).map { node.messages(with: contact)[$0].id })
        #expect(!files.isEmpty && list.rowFrames.keys.allSatisfy(files.contains))
        try capture(window, as: "10-filter-files")

        // Two characters are not enough, so they change nothing.
        session.filter = MessageFilter(text: "Re", kinds: [.pdf, .gif])
        try await Task.sleep(for: .seconds(1))
        #expect(list.rowFrames.count > 0 && list.rowFrames.keys.contains { !files.contains($0) })
        try capture(window, as: "13-filter-too-short")

        session.filter = MessageFilter(text: "nothing says this")
        try await eventually("no rows") { list.rowFrames.isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        window.setContentSize(NSSize(width: 420, height: 500))
        try await Task.sleep(for: .milliseconds(300))
        try capture(window, as: "11-filter-nothing-narrow")
        window.setContentSize(NSSize(width: 760, height: 900))

        // Clearing shows everything again, from the newest message.
        session.filter = MessageFilter()
        let newest = node.messages(with: contact).last!.id
        try await eventually("everything") { list.rowFrames[newest] != nil }
        try await Task.sleep(for: .milliseconds(300))
        #expect(try place(of: newest, in: list) == 16)
        expectFilled(list, "after clearing")

        // Hiding the bar clears the filter, and typing goes to the message field again.
        session.filter = early
        try await eventually("results") { list.rowFrames[newest] == nil }
        session.isFilterBarShown = false
        try await eventually("everything") { list.rowFrames[newest] != nil }
        try await Task.sleep(for: .milliseconds(500))
        #expect(session.filter.isEmpty)
        #expect(list.contentView.bounds.height == fullHeight)
        #expect(window.firstResponder is MessageTextView)
        expectFilled(list, "after hiding the filter bar")
    }

    private func registerFonts() throws {
        let fonts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../App/Fonts")
        for name in ["Lexend-Regular", "Lexend-SemiBold"] {
            CTFontManagerRegisterFontsForURL(fonts.appendingPathComponent("\(name).ttf") as CFURL, .process, nil)
            #expect(NSFont(name: name, size: 14) != nil)
        }
    }

    private func picture() -> CGImage {
        let context = CGContext(
            data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue)!
        for column in 0..<8 {
            context.setFillColor(CGColor(red: Double(column) / 8, green: 0.6, blue: 1 - Double(column) / 8, alpha: 1))
            context.fill(CGRect(x: column * 80, y: 0, width: 80, height: 360))
        }
        return context.makeImage()!
    }

    private nonisolated static func writeVideo(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<30 {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels), Int32(40 + frame * 4), CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
    }

    private func makeFiles() async throws -> (image: URL, pdf: URL, video: URL, code: URL, other: URL) {
        let folder = try temporaryFolder()
        let image = folder.appendingPathComponent("palette.png")
        try #require(NSBitmapImageRep(cgImage: picture()).representation(using: .png, properties: [:])).write(to: image)

        let pdf = folder.appendingPathComponent("brief.pdf")
        var page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(pdf as CFURL, mediaBox: &page, nil))
        context.beginPDFPage(nil)
        context.fill(CGRect(x: 72, y: 600, width: 300, height: 60))
        context.endPDFPage()
        context.closePDF()

        let video = folder.appendingPathComponent("clip.mp4")
        try await Self.writeVideo(to: video)

        let code = folder.appendingPathComponent("hello.py")
        try Data("import sys\n\ndef hello(name):\n    print(f\"Hello, {name}\")\n\nhello(sys.argv[1])\n# more\n".utf8).write(to: code)
        let other = folder.appendingPathComponent("archive.zip")
        try Data([0x50, 0x4B, 3, 4, 0, 0, 0xFF]).write(to: other)
        return (image, pdf, video, code, other)
    }

    @Test func showsAConversation() async throws {
        try registerFonts()
        let files = try await makeFiles()
        for (url, kind) in [(files.image, "image"), (files.pdf, "pdf"), (files.video, "video"), (files.code, "text"), (files.other, "none")] {
            let preview = await FilePreview.load(url)
            #expect("\(preview)".hasPrefix(kind), "\(url.lastPathComponent)")
        }

        let ada = try ShareNode(dataFolder: temporaryFolder(), port: 0)
        let ben = try ShareNode(dataFolder: temporaryFolder(), port: 0)
        ada.updateSettings(displayName: "Ada", port: 0)
        ben.updateSettings(displayName: "Ben", port: 0)
        ada.start()
        ben.start()
        defer { ada.stop(); ben.stop() }
        try await eventually("listeners") { ada.listeningPort != nil && ben.listeningPort != nil }

        let session = Session(node: ada)
        let window = show(ContentView(node: ada, session: session))
        defer { window.close() }
        try await Task.sleep(for: .seconds(1))
        try capture(window, as: "1-empty")

        // Ben asks, Ada accepts.
        let toAda = ben.addContact(name: "Ada", address: PeerAddress(host: "127.0.0.1", port: ada.listeningPort!)).id
        try await eventually("a request") { !ada.requests.isEmpty }
        try await Task.sleep(for: .seconds(1))
        try capture(window, as: "2-request")
        let toBen = try #require(ada.acceptRequest(ben.peerID)).id
        try await eventually("a connection") { ada.status(of: toBen) == .online && ben.status(of: toAda) == .online }
        _ = ada.addContact(name: "Studio Mac", address: PeerAddress(host: "127.0.0.1", port: 1))

        try ben.sendText("Morning! Here is the palette for the workshop.", to: toAda)
        try await ben.sendFile(at: files.image, to: toAda)
        try await eventually("delivery") { ada.messages(with: toBen).count == 2 }
        try ada.sendText("Looks good. The brief and the script are below, and more is at https://example.com/workshop.", to: toBen)
        for url in [files.pdf, files.code, files.other, files.video] { try await ada.sendFile(at: url, to: toBen) }
        try await eventually("everything") {
            ben.messages(with: toAda).count == 7 && ben.messages(with: toAda).allSatisfy { $0.state == .complete }
        }
        try await eventually("selection") { session.selection == toBen }
        try await Task.sleep(for: .seconds(2))
        try capture(window, as: "3-conversation")
        // The newest message is visible, even though previews loaded after it was added.
        let transcript = try list(in: window)
        let content = try #require(transcript.documentView)
        #expect(content.frame.height > transcript.frame.height)
        #expect(transcript.documentVisibleRect.minY == 0)

        // Scrolling up stays there when a message arrives. Sending one returns to the end.
        transcript.contentView.scroll(to: NSPoint(x: 0, y: content.frame.height - transcript.contentView.bounds.height))
        try await Task.sleep(for: .milliseconds(300))
        let first = ada.messages(with: toBen)[0].id
        let before = try place(of: first, in: transcript)
        #expect(before > 0)
        try ben.sendText("Thanks!", to: toAda)
        try await eventually("a reply") { ada.messages(with: toBen).count == 8 }
        try await Task.sleep(for: .milliseconds(500))
        #expect(try place(of: first, in: transcript) == before)
        try ada.sendText("See you there.", to: toBen)
        try await Task.sleep(for: .seconds(1))
        #expect(transcript.documentVisibleRect.minY == 0)

        window.setContentSize(NSSize(width: 760, height: 1700))
        try await Task.sleep(for: .seconds(1))
        try capture(window, as: "4-conversation-tall")
        window.appearance = NSAppearance(named: .darkAqua)
        try await Task.sleep(for: .seconds(1))
        try capture(window, as: "15-dark-conversation")
    }

    @Test func editsAndDeletesInPlace() async throws {
        try registerFonts()
        let files = try await makeFiles()
        let node = try ShareNode(dataFolder: temporaryFolder(), port: 0)
        let contact = node.addContact(name: "Ben", address: PeerAddress(host: "127.0.0.1", port: 1))
        let message = UUID()
        try node.sendText("Before", to: contact.id)
        try node.sendText("The palette and the script\nare below.", to: contact.id, in: message)
        try await node.sendFile(at: files.image, to: contact.id, in: message)
        try await node.sendFile(at: files.code, to: contact.id, in: message)
        try node.sendText("After", to: contact.id)
        let session = Session(node: node)
        let window = show(ContentView(node: node, session: session))
        defer { window.close() }
        try await Task.sleep(for: .seconds(2))
        let list = try list(in: window)
        let parts = node.parts(of: message, with: contact.id).map(\.id)
        let composer = try #require(window.firstResponder as? MessageTextView)

        // Showing the buttons moves nothing, and only the row under the pointer has them.
        let frames = list.rowFrames
        for part in parts {
            let frame = try #require(frames[part])
            list.hover(at: list.documentView!.convert(NSPoint(x: 200, y: frame.midY), to: nil))
            #expect(list.hoveredRow == part)
            try await Task.sleep(for: .milliseconds(200))
            #expect(list.rowFrames == frames)
            if part == parts[1] { try capture(window, as: "20-toolbar-beside-a-file") }
        }
        window.setContentSize(NSSize(width: 420, height: 900))
        try await Task.sleep(for: .milliseconds(500))
        let narrow = try #require(list.rowFrames[parts[1]])
        list.hover(at: list.documentView!.convert(NSPoint(x: 200, y: narrow.midY), to: nil))
        try await Task.sleep(for: .milliseconds(300))
        try capture(window, as: "21-toolbar-in-a-narrow-window")
        window.setContentSize(NSSize(width: 760, height: 900))
        try await Task.sleep(for: .milliseconds(500))
        list.hover(at: nil)
        #expect(list.hoveredRow == nil)

        // The first row becomes the editor, and the others make room. Typing goes to the editor.
        let edit = try #require(MessageEdit(message: message, with: contact, in: node))
        #expect(edit.draft.attachments.count == 2)
        session.edit = edit
        try await Task.sleep(for: .seconds(1))
        try capture(window, as: "17-editing")
        expectFilled(list, "while editing", isFull: false)
        #expect(parts.dropFirst().allSatisfy { list.rowFrames[$0].map { $0.height == 0 } ?? true })
        let field = try #require(window.firstResponder as? MessageTextView)
        #expect(field !== composer && field.string == "The palette and the script\nare below.")

        // Escape changes nothing, and typing goes to the message field again.
        field.insertText(" More", replacementRange: field.selectedRange())
        #expect(edit.draft.text.hasSuffix("below. More"))
        let before = node.messages(with: contact.id)
        field.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try await Task.sleep(for: .milliseconds(500))
        #expect(session.edit == nil && node.messages(with: contact.id) == before)
        #expect(window.firstResponder === composer)

        // Return applies the changes.
        let second = try #require(MessageEdit(message: message, with: contact, in: node))
        session.edit = second
        try await Task.sleep(for: .milliseconds(500))
        second.draft.attachments.removeFirst()
        second.draft.text = "Only the script is below."
        try await Task.sleep(for: .milliseconds(500))
        try capture(window, as: "18-editing-without-the-picture")
        try #require(window.firstResponder as? MessageTextView).doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await eventually("the edit") { session.edit == nil }
        try await Task.sleep(for: .seconds(1))
        #expect(node.parts(of: message, with: contact.id).map(\.id) == [parts[0], parts[2]])
        #expect(Set(list.rowFrames.keys) == Set(node.messages(with: contact.id).map(\.id)))
        expectFilled(list, "after editing", isFull: false)
        try capture(window, as: "19-edited")

        node.deleteMessage(message, with: contact.id)
        try await Task.sleep(for: .milliseconds(500))
        #expect(Set(list.rowFrames.keys) == Set(node.messages(with: contact.id).map(\.id)))
        #expect(list.rowFrames.count == 2)
        expectFilled(list, "after deleting", isFull: false)
    }

    /// The list only knows the newest rows. Deleting the oldest of those, or a visible one, leaves no gaps.
    @Test func deletesFromALongConversation() async throws {
        try registerFonts()
        let (node, contact) = try makeLongConversation(2_000)
        let window = show(ContentView(node: node, session: Session(node: node)))
        defer { window.close() }
        try await Task.sleep(for: .seconds(1))
        let list = try list(in: window)
        list.contentView.scroll(to: NSPoint(x: 0, y: 600))
        for _ in 0..<10 {
            let frames = list.rowFrames
            let mine = node.messages(with: contact).filter { $0.isMine && frames[$0.id] != nil }
            for message in [mine.first, mine.last].compactMap({ $0 }) {
                node.deleteMessage(message.messageID, with: contact)
                try await Task.sleep(for: .milliseconds(100))
                #expect(list.rowFrames[message.id] == nil)
                expectFilled(list, "after deleting")
            }
        }
        #expect(list.rowFrames.count < 200)
        #expect(list.contentView.bounds.minY > 0)
    }

    @Test func showsTheComposerAndSheets() async throws {
        try registerFonts()
        let files = try await makeFiles()
        var draft = Draft()
        draft.text = "Two files, and a message\nthat takes two lines."
        draft.attachments = [files.image, files.code].map { Draft.Attachment(url: $0) }
        let node = try ShareNode(dataFolder: temporaryFolder(), port: 0)
        let session = Session(node: node)
        for dark in [false, true] {
            let window = show(VStack(alignment: .leading) {
                ContactSheet(node: node, session: session, contact: nil)
                Line()
                SettingsSheet(node: node)
                Line()
                ComposerView(recipient: "Ben", draft: .constant(draft), chooseFile: {}, attach: { _ in }, send: {})
            }, dark: dark)
            defer { window.close() }
            try await Task.sleep(for: .seconds(1))
            try capture(window, as: dark ? "16-dark-composer-and-sheets" : "5-composer-and-sheets")
        }
    }

    @Test func findsLinksUnderThePointer() throws {
        try registerFonts()
        let words = String(repeating: "word ", count: 30)
        let text = "https://a.example \(words)https://b.example"
        let view = LinkCursorView(frame: .zero)
        view.text = text
        view.links = Links.find(in: text).map { NSRange($0.range, in: text) }
        let size = NSHostingController(rootView: Text(text).font(.lexend()))
            .sizeThatFits(in: NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
        view.setFrameSize(size)
        let places = view.places()
        #expect(places.count == 2)
        let first = try #require(places.first), last = try #require(places.last)
        #expect(first.minX == 0 && first.minY == 0 && first.width > 80 && first.width < 200)
        #expect(abs(last.maxY - size.height) < 1 && last.height < 25 && last.maxX <= size.width + 1)
    }

    @Test func describesAMessageInItsNotification() {
        let ben = Contact(id: UUID(), name: "Ben", address: PeerAddress(host: "ben.local", port: 9999))
        func content(_ body: MessageBody) -> UNNotificationContent {
            Notifier.content(
                for: ChatMessage(id: UUID(), order: 1, sentAt: Date(), isMine: false, body: body, state: .complete), from: ben)
        }
        let text = content(.text("Lunch?"))
        #expect(text.title == "Ben" && text.body == "Lunch?")
        #expect(text.threadIdentifier == ben.id.uuidString)
        #expect(content(.file(FileInfo(name: "brief.pdf", size: 1000))).body.hasPrefix("Shared a file: brief.pdf ("))
        #expect(content(.text(String(repeating: "a", count: 9000))).body.count == 500)
    }
}
