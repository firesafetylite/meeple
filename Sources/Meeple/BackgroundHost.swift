import AppKit
import SwiftUI
import ServiceManagement
import UserNotifications
import MeepleCore
import MeepleUI

/// Keeps Meeple running with no window: closing the last window doesn't quit.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MainActor.assumeIsolated { BackgroundHost.shared?.openMainWindow() } }
        return true
    }
}

/// The app-side adapters for the core: presence, sleep/wake, notifications and login item.
/// Everything here only feeds plain calls into AppModel; the core never sees AppKit.
@MainActor
final class BackgroundHost: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static weak var shared: BackgroundHost?

    let model: AppModel
    let loginItem: LoginItemController
    /// Set by the menu bar label, which lives as long as the app.
    var openWindowAction: (() -> Void)?
    private var windowVisible = false
    private var observers: [NSObjectProtocol] = []

    /// True when running as a real .app bundle (not `swift run`).
    static var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    init(model: AppModel) {
        self.model = model
        self.loginItem = LoginItemController(service: Self.isBundledApp ? LiveLoginItemService() : nil)
        super.init()
        Self.shared = self
        if Self.isBundledApp {
            let notifier = LiveNotifier()
            notifier.model = model
            model.notifier = notifier
            UNUserNotificationCenter.current().delegate = self
        }
        let app = NotificationCenter.default
        observers.append(app.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePresence() }
        })
        observers.append(app.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePresence() }
        })
        observers.append(app.addObserver(forName: NSWindow.didMiniaturizeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePresence() }
        })
        observers.append(app.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePresence() }
        })
        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.systemWillSleep() }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.systemDidWake() }
        })
    }

    /// ContentView reports when the main window appears or closes.
    func mainWindow(visible: Bool) {
        windowVisible = visible
        updatePresence()
    }

    private func updatePresence() {
        let miniaturized = NSApp.windows.contains { $0.isMiniaturized } && !NSApp.windows.contains { $0.isVisible && $0.canBecomeMain && !$0.isMiniaturized }
        model.setPresence(windowVisible: windowVisible && !miniaturized, appActive: NSApp.isActive)
    }

    func openMainWindow() {
        openWindowAction?()
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Clicking a notification opens Meeple on that bot. There are no notification actions, so
    /// nothing here can approve or deny a card.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let raw = response.notification.request.content.userInfo["botID"] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if let raw, let id = UUID(uuidString: raw) { self.model.openFromNotification(botID: id) }
                self.openMainWindow()
            }
        }
        completionHandler()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
}

/// UserNotifications. Permission is requested only from Settings (via AppModel).
@MainActor
final class LiveNotifier: Notifier {
    /// Looks up a bot so the notification can show its meeple.
    weak var model: AppModel?
    func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func post(_ notification: BotNotification) {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.userInfo = ["botID": notification.botID.uuidString]
        if let bot = model?.bot(notification.botID), let attachment = Self.iconAttachment(bot) {
            content.attachments = [attachment]
        }
        // No categoryIdentifier: the notification has no buttons.
        let request = UNNotificationRequest(identifier: "\(notification.botID.uuidString)-\(notification.kind.rawValue)",
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// The bot's meeple as a PNG in the temp folder (UserNotifications moves the file).
    private static func iconAttachment(_ bot: Bot) -> UNNotificationAttachment? {
        guard let png = MeepleRenderer.pngData(icon: bot.meepleIcon, colorHex: bot.colorHex) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("meeple-icon-\(UUID().uuidString).png")
        guard (try? png.write(to: url)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: "icon", url: url)
    }
}

/// SMAppService.mainApp: registers Meeple.app itself as a login item.
@MainActor
final class LiveLoginItemService: LoginItemService {
    var status: LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered: return .notRegistered
        case .notFound: return .notFound
        @unknown default: return .notFound
        }
    }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}

// MARK: Menu bar

struct MenuBarLabel: View {
    @ObservedObject var model: AppModel
    let host: BackgroundHost
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: symbol)
            .onAppear { host.openWindowAction = { openWindow(id: "main") } }
            .accessibilityLabel("Meeple: \(model.activity.summary)")
    }

    private var symbol: String {
        let a = model.activity
        if a.paused { return "pause.circle" }
        if a.waitingForApproval > 0 { return "exclamationmark.bubble" }
        if a.working > 0 { return "ellipsis.bubble" }
        return "bubble.left.and.bubble.right"
    }
}

struct MenuBarMenu: View {
    @ObservedObject var model: AppModel
    let host: BackgroundHost

    var body: some View {
        Text(model.activity.summary)
        Divider()
        Button(model.isPaused ? "Resume All" : "Pause All") {
            if model.isPaused { model.resumeAll() } else { model.pauseAll() }
        }
        Button("Open Meeple") { host.openMainWindow() }
        Divider()
        Button("Quit Meeple") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
