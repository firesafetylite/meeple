import SwiftUI
import MeepleCore

@main
struct MeepleApp: App {
    @StateObject private var model: AppModel
    @StateObject private var ui = UIState()

    init() {
        let storage: MeepleStorage
        do {
            storage = try MeepleStorage(root: MeepleStorage.defaultRoot())
        } catch {
            fatalError("Meeple couldn't create its data folder: \(error.localizedDescription)")
        }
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
}

struct BotRef: Identifiable, Equatable {
    let id: UUID
}
