import AppKit
import AVFoundation
import SwiftUI
import Testing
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

    private func show(_ view: some View) -> NSWindow {
        NSApplication.shared.setActivationPolicy(.accessory)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view
            .font(.lexend()).foregroundStyle(.black).background(.white).preferredColorScheme(.light))
        window.orderFrontRegardless()
        return window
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
        let transcript = try #require(scrollViews(in: window.contentView!).max { $0.frame.height < $1.frame.height })
        let content = try #require(transcript.documentView)
        #expect(content.frame.height > transcript.frame.height)
        #expect(content.isFlipped)
        #expect(transcript.documentVisibleRect.maxY >= content.frame.height - 20)

        // Scrolling up stays there when a message arrives. Sending one returns to the end.
        transcript.contentView.scroll(to: .zero)
        try await Task.sleep(for: .milliseconds(300))
        try ben.sendText("Thanks!", to: toAda)
        try await eventually("a reply") { ada.messages(with: toBen).count == 8 }
        try await Task.sleep(for: .milliseconds(500))
        #expect(transcript.documentVisibleRect.minY < 20)
        try ada.sendText("See you there.", to: toBen)
        try await Task.sleep(for: .seconds(1))
        #expect(transcript.documentVisibleRect.maxY >= content.frame.height - 20)

        window.setContentSize(NSSize(width: 760, height: 1700))
        try await Task.sleep(for: .seconds(1))
        try capture(window, as: "4-conversation-tall")
    }

    @Test func showsTheComposerAndSheets() async throws {
        try registerFonts()
        let files = try await makeFiles()
        var draft = Draft()
        draft.text = "Two files, and a message\nthat takes two lines."
        draft.attachments = [files.image, files.code].map { Draft.Attachment(url: $0) }
        let node = try ShareNode(dataFolder: temporaryFolder(), port: 0)
        let session = Session(node: node)
        let window = show(VStack(alignment: .leading) {
            ContactSheet(node: node, session: session, contact: nil)
            Line()
            SettingsSheet(node: node)
            Line()
            ComposerView(recipient: "Ben", draft: .constant(draft), chooseFile: {}, attach: { _ in }, send: {})
        })
        defer { window.close() }
        try await Task.sleep(for: .seconds(1))
        try capture(window, as: "5-composer-and-sheets")
    }
}
