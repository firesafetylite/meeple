import SwiftUI
import MeepleCore
import Sparkle

@main
struct MeepleApp: App {
    @StateObject private var model: AppModel
    @StateObject private var ui = UIState()
    /// Sparkle's standard updater. It only checks the feed in Info.plist (SUFeedURL) and
    /// installs updates whose EdDSA signature matches SUPublicEDKey.
    private let updaterController: SPUStandardUpdaterController

    init() {
        let storage: MeepleStorage
        do {
            storage = try MeepleStorage(root: MeepleStorage.defaultRoot())
        } catch {
            fatalError("Meeple couldn't create its data folder: \(error.localizedDescription)")
        }
        // Builds without a feed URL (e.g. `swift run`) skip the updater entirely.
        let hasFeed = (Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String).map { !$0.isEmpty } ?? false
        updaterController = SPUStandardUpdaterController(startingUpdater: hasFeed, updaterDelegate: nil, userDriverDelegate: nil)
        _model = StateObject(wrappedValue: AppModel(storage: storage, secrets: KeychainSecretStore()))
    }

    var body: some Scene {
        WindowGroup("Meeple") {
            ContentView()
                .environmentObject(model)
                .environmentObject(ui)
                .frame(minWidth: 720, minHeight: 460)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesView(updater: updaterController.updater)
            }
            CommandGroup(replacing: .newItem) {
                Button("New Bot…") { ui.editor = .create }
                    .keyboardShortcut("n", modifiers: .command)
            }
            CommandMenu("Bots") {
                Button(model.isPaused ? "Resume All" : "Pause All") {
                    if model.isPaused { model.resumeAll() } else { model.pauseAll() }
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Memory…") {
                    if let id = model.selectedBotID { ui.memoryFor = BotRef(id: id) }
                }
                .disabled(model.selectedBotID == nil)
                Button("Team Feed…") { ui.teamFeed = TeamFeedRequest(focus: nil) }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                Button("Connectors…") { ui.connectorsOpen = true }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
                .environmentObject(model)
        }
    }
}

/// Which sheet or dialog is showing.
@MainActor
final class UIState: ObservableObject {
    enum Editor: Identifiable, Equatable {
        case create
        case edit(UUID)
        var id: String {
            switch self {
            case .create: return "create"
            case .edit(let id): return id.uuidString
            }
        }
    }

    @Published var editor: Editor?
    @Published var renaming: UUID?
    @Published var renameText = ""
    @Published var confirmingDelete: UUID?
    /// The bot whose Memory sheet is open.
    @Published var memoryFor: BotRef?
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

struct BotRef: Identifiable, Equatable {
    let id: UUID
}
