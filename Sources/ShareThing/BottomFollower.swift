import AppKit
import SwiftUI

/// Placed behind a scroll view's content, keeps the end of it in view while messages arrive and previews
/// load, until the user scrolls up. Sending a message returns to the end.
///
/// SwiftUI can only do this itself from macOS 15.
struct BottomFollower: NSViewRepresentable {
    let newestOwnMessage: UUID?

    func makeNSView(context: Context) -> FollowerView {
        let view = FollowerView()
        view.newestOwnMessage = newestOwnMessage
        return view
    }

    func updateNSView(_ view: FollowerView, context: Context) {
        guard view.newestOwnMessage != newestOwnMessage else { return }
        view.newestOwnMessage = newestOwnMessage
        view.follow()
    }

    final class FollowerView: NSView {
        private struct Extent {
            var content: CGFloat = 0
            var visible: CGFloat = 0
            var bottom: CGFloat = 0
            var isAtBottom: Bool { bottom >= content - 20 }
        }

        var newestOwnMessage: UUID?
        private var follows = true
        private var isScrollScheduled = false
        private var last = Extent()
        private weak var scrollView: NSScrollView?

        // Clicks and drops belong to the views in front and behind.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard window != nil, let scrollView = enclosingScrollView, let document = scrollView.documentView else { return }
            self.scrollView = scrollView
            let clip = scrollView.contentView
            document.postsFrameChangedNotifications = true
            clip.postsFrameChangedNotifications = true
            clip.postsBoundsChangedNotifications = true
            center.addObserver(self, selector: #selector(changed), name: NSView.frameDidChangeNotification, object: document)
            center.addObserver(self, selector: #selector(changed), name: NSView.frameDidChangeNotification, object: clip)
            center.addObserver(self, selector: #selector(changed), name: NSView.boundsDidChangeNotification, object: clip)
            follow()
        }

        func follow() {
            follows = true
            scheduleScroll()
        }

        @objc private func changed() {
            guard let scrollView, let document = scrollView.documentView else { return }
            let clip = scrollView.contentView.bounds
            let new = Extent(content: document.frame.height, visible: clip.height, bottom: clip.maxY)
            defer { last = new }
            if new.isAtBottom {
                follows = true
            } else if new.content == last.content, new.visible == last.visible, new.bottom < last.bottom {
                // Nothing changed size, so the user scrolled up.
                follows = false
            } else if follows {
                scheduleScroll()
            }
        }

        /// Scrolls once the current layout is finished.
        private func scheduleScroll() {
            guard !isScrollScheduled else { return }
            isScrollScheduled = true
            Task { [weak self] in
                guard let self else { return }
                isScrollScheduled = false
                guard follows, let scrollView, let document = scrollView.documentView else { return }
                let clip = scrollView.contentView
                clip.scroll(to: NSPoint(x: 0, y: max(0, document.frame.height - clip.bounds.height)))
                scrollView.reflectScrolledClipView(clip)
            }
        }
    }
}
