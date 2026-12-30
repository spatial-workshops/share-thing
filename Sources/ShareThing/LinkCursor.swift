import AppKit
import SwiftUI

/// Shows the pointing hand over the links in a message. Text that can be selected shows the text cursor
/// everywhere, so this goes on top of it. Clicks and selections pass through.
struct LinkCursor: NSViewRepresentable {
    let text: String
    let links: [NSRange]

    func makeNSView(context: Context) -> LinkCursorView { LinkCursorView() }

    func updateNSView(_ view: LinkCursorView, context: Context) {
        view.text = text
        view.links = links
    }
}

final class LinkCursorView: NSView {
    var text = "" { didSet { if text != oldValue { measured = nil } } }
    var links: [NSRange] = [] { didSet { if links != oldValue { measured = nil } } }
    private var measured: (size: NSSize, places: [NSRect])?
    private var isOverLink = false

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        if Self.mode == "C" {
            for place in places() { addTrackingArea(NSTrackingArea(rect: place, options: [.cursorUpdate, .activeInKeyWindow], owner: self)) }
        }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { follow(event) }
    override func mouseMoved(with event: NSEvent) { follow(event) }
    override func mouseExited(with event: NSEvent) { isOverLink = false }

    static let mode = CommandLine.arguments.firstIndex(of: "--link-mode").map { CommandLine.arguments[$0 + 1] } ?? "A"
    override func resetCursorRects() {
        NSLog("LINKTEST resetCursorRects")
        if Self.mode == "B" { places().forEach { addCursorRect($0, cursor: .pointingHand) } }
    }
    override func cursorUpdate(with event: NSEvent) {
        NSLog("LINKTEST cursorUpdate")
        if Self.mode == "C" { NSCursor.pointingHand.set() }
    }

    private func follow(_ event: NSEvent) {
        NSLog("LINKTEST follow \(event.type.rawValue) \(convert(event.locationInWindow, from: nil)) \(bounds) \(places())")
        guard Self.mode == "A" || Self.mode == "G" else { return }
        if Self.mode == "G" { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { NSCursor.pointingHand.set() } }
        let point = convert(event.locationInWindow, from: nil)
        let wasOverLink = isOverLink
        isOverLink = places().contains { $0.contains(point) }
        guard isOverLink || wasOverLink else { return }
        let cursor = isOverLink ? NSCursor.pointingHand : .iBeam
        // After the text below has handled the same event and set its own.
        DispatchQueue.main.async { [weak self] in
            if self?.isOverLink == (cursor == .pointingHand) { cursor.set() }
        }
    }

    /// Where the links are. Lays the text out again as it is shown, because SwiftUI doesn't tell.
    func places() -> [NSRect] {
        if let measured, measured.size == bounds.size { return measured.places }
        let storage = NSTextStorage(
            string: text, attributes: [.font: NSFont(name: "Lexend-Regular", size: 14) ?? .systemFont(ofSize: 14)])
        let layout = NSLayoutManager()
        // The view is as wide as its longest line, rounded.
        let container = NSTextContainer(size: NSSize(width: bounds.width + 1, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let height = layout.usedRect(for: container).height
        let scale = height > 0 ? bounds.height / height : 1
        var places: [NSRect] = []
        for link in links {
            layout.enumerateEnclosingRects(
                forGlyphRange: layout.glyphRange(forCharacterRange: link, actualCharacterRange: nil),
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container
            ) { rect, _ in
                places.append(NSRect(
                    x: rect.minX, y: rect.minY * scale, width: rect.width, height: rect.height * scale))
            }
        }
        // The layout doesn't keep its text alive.
        withExtendedLifetime(storage) {}
        measured = (bounds.size, places)
        return places
    }
}

struct LinkTest: ViewModifier {
    @State var over = false
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            switch LinkCursorView.mode {
            case "D": content.overlay { Color.clear.contentShape(Rectangle()).onTapGesture {}.pointerStyle(.link) }
            case "E": content.overlay { Color.clear.contentShape(Rectangle()).pointerStyle(.link).allowsHitTesting(false) }
            case "F": content.onContinuousHover { if case .active = $0 { over = true } else { over = false } }.pointerStyle(over ? .link : nil)
            case "H": content.onContinuousHover { _ in NSCursor.pointingHand.set() }
            default: content
            }
        }
    }
}
