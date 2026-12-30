import AppKit

/// Brings the window to the front, wherever it is: behind another app, hidden, minimized, or closed.
@MainActor
final class AppWindow: NSObject {
    static let shared = AppWindow()
    private var activation: Task<Void, Never>?

    func bringForward() {
        if NSApp.isHidden {
            // Activating a hidden app shows its window but can leave it behind another app,
            // so wait until it is no longer hidden.
            NotificationCenter.default.addObserver(
                self, selector: #selector(didUnhide), name: NSApplication.didUnhideNotification, object: nil)
            NSApp.unhide(nil)
        } else {
            reopen()
        }
    }

    @objc private func didUnhide() {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didUnhideNotification, object: nil)
        reopen()
    }

    private func reopen() {
        // The event that the Dock sends. It restores a minimized window and reopens a closed one.
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: .currentProcess(), returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        do {
            try event.sendEvent(options: .noReply, timeout: TimeInterval(kAEDefaultTimeout))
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
}
