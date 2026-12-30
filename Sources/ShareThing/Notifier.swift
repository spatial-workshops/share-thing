import AppKit
import Combine
import ShareThingCore
import UserNotifications

/// Shows a system notification for each message that arrives while the app isn't focused.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private nonisolated static let contactKey = "contact"
    private let open: (UUID) -> Void
    private var permission: AnyCancellable?

    /// Nil outside an app bundle, where macOS has no notifications.
    /// - Parameter open: Called with a collaborator when their notification is clicked.
    init?(node: ShareNode, open: @escaping (UUID) -> Void) {
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        self.open = open
        super.init()
        UNUserNotificationCenter.current().delegate = self
        node.onReceive = { [weak self] in self?.received($0, from: $1) }
        node.onDelete = { deleted in
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: deleted.map(\.uuidString))
        }
        // Ask once there is someone to hear from. macOS shows its question only the first time.
        permission = node.$contacts.first { !$0.isEmpty }.sink { _ in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { @Sendable _, error in
                if let error { NSLog("Notifications aren't available: \(error)") }
            }
        }
    }

    private func received(_ message: ChatMessage, from contact: Contact) {
        // Without a key window, such as after closing it, nobody sees the message either.
        if NSApp.isActive, NSApp.keyWindow != nil { return }
        let request = UNNotificationRequest(
            identifier: message.id.uuidString, content: Self.content(for: message, from: contact), trigger: nil)
        UNUserNotificationCenter.current().add(request) { @Sendable error in
            if let error { NSLog("Couldn't show a notification: \(error)") }
        }
    }

    static func content(for message: ChatMessage, from contact: Contact) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = contact.name
        content.body = switch message.body {
        case .text(let text): String(text.prefix(500))
        case .file(let info): "Shared a file: \(info.name) (\(info.size.formatted(.byteCount(style: .file))))"
        }
        content.sound = .default
        content.threadIdentifier = contact.id.uuidString
        content.userInfo = [contactKey: contact.id.uuidString]
        return content
    }

    /// Clears a conversation's notifications once it has been read.
    func removeNotifications(from contact: UUID) {
        let thread = contact.uuidString
        UNUserNotificationCenter.current().getDeliveredNotifications { @Sendable delivered in
            let read = delivered.filter { $0.request.content.threadIdentifier == thread }.map(\.request.identifier)
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: read)
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    /// macOS asks this if the app counts as being in front. `received` has already decided.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let contact = (response.notification.request.content.userInfo[Self.contactKey] as? String).flatMap(UUID.init)
        Task { @MainActor in
            if let contact { open(contact) }
            AppWindow.shared.bringForward()
        }
        completionHandler()
    }
}
