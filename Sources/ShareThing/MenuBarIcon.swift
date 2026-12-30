import AppKit

/// The menu bar icon. One click brings the window forward, as clicking the Dock icon does.
/// SwiftUI's MenuBarExtra can only open a menu or a panel, so this uses AppKit.
@MainActor
final class MenuBarIcon: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var activation: Task<Void, Never>?

    override init() {
        super.init()
        item.button?.image = Self.image()
        item.button?.toolTip = "Show ShareThing"
        item.button?.setAccessibilityLabel("Show ShareThing")
        item.button?.target = self
        item.button?.action = #selector(showApp)
    }

    @objc private func showApp() {
        if NSApp.isHidden {
            // Activating a hidden app shows its window but can leave it behind another app,
            // so wait until it is no longer hidden.
            NotificationCenter.default.addObserver(
                self, selector: #selector(didUnhide), name: NSApplication.didUnhideNotification, object: nil)
            NSApp.unhide(nil)
        } else {
            bringForward()
        }
    }

    @objc private func didUnhide() {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didUnhideNotification, object: nil)
        bringForward()
    }

    private func bringForward() {
        // The event that the Dock sends. It restores a minimized window and reopens a closed one.
        let reopen = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: .currentProcess(), returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        do {
            try reopen.sendEvent(options: .noReply, timeout: TimeInterval(kAEDefaultTimeout))
        } catch {
            NSLog("Couldn't reopen the window: \(error)")
        }
        activation?.cancel()
        activation = Task {
            // macOS can ignore this until the window is on screen, and a minimized window takes
            // a moment to get there. Stop as soon as it works, or after 2 seconds.
            for _ in 0..<20 {
                NSApp.activate(ignoringOtherApps: true)
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                if NSWorkspace.shared.frontmostApplication == .current { return }
            }
        }
    }

    /// The speech bubble from the app icon. As a template, it follows the menu bar's color.
    private static func image() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let path = NSBezierPath()
            path.windingRule = .evenOdd
            func add(_ points: [(CGFloat, CGFloat)]) {
                path.move(to: NSPoint(x: points[0].0, y: points[0].1))
                for point in points.dropFirst() { path.line(to: NSPoint(x: point.0, y: point.1)) }
                path.close()
            }
            add([(1, 2), (17, 2), (17, 13), (8, 13), (4, 16.5), (4, 13), (1, 13)])
            add([(8, 4), (10, 4), (10, 6), (12, 6), (12, 8), (10, 8), (10, 10), (8, 10), (8, 8), (6, 8), (6, 6), (8, 6)]
                .map { ($0.0, $0.1 + 0.5) })
            NSColor.black.setFill()
            path.fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}
