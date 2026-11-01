import SwiftUI
import MeepleCore
import MeepleUI
import Sparkle

@main
struct MeepleApp: App {
    @StateObject private var model: AppModel
    @StateObject private var ui = UIState()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// Presence, sleep/wake, notifications and login item for the core.
    @StateObject private var host: BackgroundHost
    /// Sparkle's standard updater. It only checks the feed in Info.plist (SUFeedURL) and
    /// installs updates whose EdDSA signature matches SUPublicEDKey.
    private let updaterController: SPUStandardUpdaterController

    init() {
        Attachments.svgRasterizer = { SVGRasterizer.png($0, maxPixel: $1) }
        let storage: MeepleStorage
        do {
            storage = try MeepleStorage(root: MeepleStorage.defaultRoot())
        } catch {
            fatalError("Meeple couldn't create its data folder: \(error.localizedDescription)")
        }
        // Builds without a feed URL (e.g. `swift run`) skip the updater entirely.
        let hasFeed = (Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String).map { !$0.isEmpty } ?? false
        updaterController = SPUStandardUpdaterController(startingUpdater: hasFeed, updaterDelegate: nil, userDriverDelegate: nil)
        let core = AppModel(storage: storage, secrets: FileSecretStore(directory: storage.root, legacy: KeychainSecretStore()))
        _model = StateObject(wrappedValue: core)
        _host = StateObject(wrappedValue: BackgroundHost(model: core))
    }

    @AppStorage("meeple.teamPanelHidden") private var teamPanelHidden = false

    var body: some Scene {
        // One main window. Closing it leaves Meeple running in the menu bar.
        Window("Meeple", id: "main") {
            ContentView()
                .environmentObject(model)
                .environmentObject(ui)
                .frame(minWidth: 640, minHeight: 440)
                .onAppear { host.mainWindow(visible: true) }
                .onDisappear { host.mainWindow(visible: false) }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 720)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesView(updater: updaterController.updater)
            }
            CommandGroup(replacing: .newItem) {
                Button("New Bot…") { ui.editor = .create }
                    .keyboardShortcut("n", modifiers: .command)
            }
            CommandMenu("Bots") {
                Button("Edit Bot…") { ui.open(.botsMenuSettings(model.selectedBotID)) }
                    .keyboardShortcut(",", modifiers: [.command, .option])
                    .disabled(model.selectedBotID == nil)
                Button("Memory…") { ui.open(.botsMenuMemory(model.selectedBotID)) }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                    .disabled(model.selectedBotID == nil)
                Button("New Group Chat…") { ui.groupEditor = .create }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Team Feed…") { ui.teamFeed = TeamFeedRequest(focus: nil) }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                SearchMenuItem()
                ActivityLogMenuItem()
                RoutinesMenuItem()
                Button(teamPanelHidden ? "Show Team Activity" : "Hide Team Activity") { teamPanelHidden.toggle() }
                    .keyboardShortcut("t", modifiers: [.command, .option])
                Divider()
                Button("Export Bot…") {
                    if let id = model.selectedBotID { BotTransfer.exportBots(model: model, ids: [id]) }
                }
                .disabled(model.selectedBotID == nil)
                Button("Export All…") { BotTransfer.exportBots(model: model, ids: model.bots.map(\.id)) }
                    .disabled(model.bots.isEmpty)
                Button("Import…") { BotTransfer.importBots(model: model) { model.select($0) } }
            }
        }

        Window("Search", id: "search") {
            SearchView()
                .environmentObject(model)
        }
        .defaultSize(width: 600, height: 520)

        Window("Routines", id: "routines") {
            RoutinesView()
                .environmentObject(model)
        }
        .defaultSize(width: 600, height: 520)

        Window("Activity Log", id: "activity") {
            ActivityLogView(log: model.activityLog)
                .environmentObject(model)
        }
        .defaultSize(width: 640, height: 560)

        Settings {
            SettingsView()
                .environmentObject(model)
                .environmentObject(host.loginItem)
        }

        MenuBarExtra {
            MenuBarMenu(model: model, host: host)
        } label: {
            MenuBarLabel(model: model, host: host)
        }
    }
}

/// Which sheet or dialog is showing.
@MainActor
final class UIState: ObservableObject {
    enum Editor: Identifiable, Equatable {
        case create
        var id: String { "create" }
    }

    @Published var editor: Editor?
    enum GroupEditor: Identifiable, Equatable {
        case create
        case edit(UUID)
        var id: String { if case .edit(let u) = self { return "edit-\(u)" } else { return "create" } }
    }
    @Published var groupEditor: GroupEditor?
    @Published var renaming: UUID?
    @Published var renameText = ""
    @Published var confirmingDelete: UUID?
    /// The open per-bot settings sheet and its tab.
    @Published var botSettings: BotSettingsRequest?
    func open(_ entry: BotSettingsEntry) { if let r = entry.request { botSettings = r } }
    /// The Team feed sheet, optionally scrolled to one task.
    @Published var teamFeed: TeamFeedRequest?
    /// The Connectors sheet.
    @Published var connectorsOpen = false
}

/// "Check for Updates…" menu item, enabled when Sparkle can check.
final class CheckForUpdatesModel: ObservableObject {
    @Published var canCheck = false
    init(updater: SPUUpdater) {
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
    }
}

struct CheckForUpdatesView: View {
    @ObservedObject private var model: CheckForUpdatesModel
    private let updater: SPUUpdater
    init(updater: SPUUpdater) {
        self.updater = updater
        model = CheckForUpdatesModel(updater: updater)
    }
    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!model.canCheck)
    }
}

struct TeamFeedRequest: Identifiable, Equatable {
    let id = UUID()
    let focus: UUID?
}

