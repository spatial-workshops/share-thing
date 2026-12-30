import AppKit
import SwiftUI

/// Tells whether the pointer is over a view, for use as its background. SwiftUI's `onHover` needs a content shape
/// to include the gaps in a row, and that takes the text cursor away from text that can be selected.
struct RowHover: NSViewRepresentable {
    @Binding var isHovering: Bool

    func makeNSView(context: Context) -> RowHoverView { RowHoverView() }

    func updateNSView(_ view: RowHoverView, context: Context) {
        view.changed = { isHovering = $0 }
    }
}

final class RowHoverView: NSView {
    var changed: (Bool) -> Void = { _ in }
    private var isInside = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        // Scrolling moves rows under a pointer that stays where it is.
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        set(window.isKeyWindow && visibleRect.contains(point))
    }

    override func mouseEntered(with event: NSEvent) { set(true) }
    override func mouseExited(with event: NSEvent) { set(false) }

    private func set(_ isInside: Bool) {
        guard isInside != self.isInside else { return }
        self.isInside = isInside
        // Not during a view update.
        Task { [weak self] in
            guard let self else { return }
            changed(self.isInside)
        }
    }
}
