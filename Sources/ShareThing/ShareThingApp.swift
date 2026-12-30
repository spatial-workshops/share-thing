import AppKit
import ShareThingCore
import SwiftUI

@main
struct ShareThingApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var session = Session()

    var body: some Scene {
        WindowGroup {
            Group {
                if let node = session.node {
                    ContentView(node: node, session: session)
                } else {
                    Text(session.launchError ?? "").textSelection(.enabled).padding(40)
                }
            }
            .font(.lexend())
            .foregroundStyle(.ink)
            .background(.paper)
            .tint(.ink)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 760, height: 640)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Collaborator…") { session.sheet = .add }
                    .keyboardShortcut("n")
                    .disabled(session.node == nil)
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { session.sheet = .settings }
                    .keyboardShortcut(",")
                    .disabled(session.node == nil)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var activity: NSObjectProtocol?
    private var menuBarIcon: MenuBarIcon?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep connections alive in the background. The Mac can still go to sleep.
        activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Staying connected to collaborators")
        menuBarIcon = MenuBarIcon()
    }

    // Keep receiving when the window is closed. Clicking the Dock or menu bar icon opens it again.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// What the window shows, and the node behind it.
@MainActor
final class Session: ObservableObject {
    enum Sheet: Identifiable, Hashable {
        case add, settings
        case edit(Contact)
        var id: Self { self }
    }

    @Published var sheet: Sheet?
    @Published var selection: UUID? {
        didSet { if selection != oldValue { filter = MessageFilter() } }
    }
    /// Which messages of the selected conversation to show.
    @Published var filter = MessageFilter()
    /// Hiding the filter bar also clears the filter, so that no messages are missing without a visible reason.
    @Published var isFilterBarShown = false {
        didSet { if !isFilterBarShown { filter = MessageFilter() } }
    }
    /// The one message that is being edited. It stays open while another conversation is selected.
    @Published var edit: MessageEdit?
    private(set) var node: ShareNode?
    private(set) var launchError: String?
    private(set) var notifier: Notifier?

    /// `--port` and `--data-folder` make it possible to run two copies on one Mac.
    init(arguments: [String] = CommandLine.arguments) {
        func value(of option: String) -> String? {
            arguments.firstIndex(of: option).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        }
        let folder = value(of: "--data-folder").map { URL(fileURLWithPath: $0) }
            ?? URL.applicationSupportDirectory.appendingPathComponent("ShareThing")
        do {
            let node = try ShareNode(dataFolder: folder, port: value(of: "--port").flatMap(UInt16.init))
            self.node = node
            notifier = Notifier(node: node) { [weak self] in self?.show($0) }
            node.start()
            selection = node.contacts.first?.id
        } catch {
            launchError = "ShareThing couldn't open its data in \(folder.path).\n\n\(error.localizedDescription)"
        }
    }

    /// Shows the newest messages with a collaborator.
    private func show(_ contact: UUID) {
        guard node?.contacts.contains(where: { $0.id == contact }) == true else { return }
        selection = contact
        filter = MessageFilter()
    }

    init(node: ShareNode) {
        self.node = node
        selection = node.contacts.first?.id
    }
}
