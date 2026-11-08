import SwiftUI
import MeepleCore

/// The Model row in New Bot: shows the app-wide model and opens Settings (change it per bot in Edit Bot).
public struct ModelRow: View {
    let modelName: String
    public init(modelName: String) { self.modelName = modelName }
    public var body: some View {
        SettingsLink {
            FormRow("Model") {
                HStack(spacing: 6) {
                    Text(modelName.isEmpty ? "Default" : "Default (\(modelName))").foregroundStyle(MeepleTheme.muted).lineLimit(1)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(MeepleTheme.muted)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("New bots use the model set in Meeple Settings. Give a bot its own model in Edit Bot.")
    }
}

/// Edit Bot's Model row: this bot's own model id, or empty for the app default (shown as the placeholder).
public struct ModelField: View {
    @Binding var text: String
    let appModel: String
    public init(text: Binding<String>, appModel: String) { _text = text; self.appModel = appModel }
    public var body: some View {
        FormRow("Model") {
            HStack(spacing: 6) {
                TextField("", text: $text, prompt: Text(appModel.isEmpty ? "App default" : appModel))
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(1)
                if !text.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button("Use app default") { text = "" }
                        .buttonStyle(.plain)
                        .font(.system(size: MeepleFont.caption))
                        .foregroundStyle(MeepleTheme.muted)
                        .fixedSize()
                        .help("Clear this bot's model so it uses \(appModel.isEmpty ? "the app model" : appModel) from Settings")
                }
            }
        }
        .help("Leave empty to use the model from Meeple Settings.")
    }
}

/// Edit Bot sheet: General page, with Memory and Connectors as pages inside it.
public struct BotSettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var connectors: ConnectorManager
    let botID: UUID
    @State var tab: BotSettingsTab
    let onManageConnectors: () -> Void
    let onDelete: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var job = ""
    @State private var colorHex = BotPalette.defaultHex
    @State private var icon = BotIcons.defaultIcon
    @State private var teammates: Set<UUID> = []
    @State private var messaging = false
    @State private var modelID = ""
    @State private var error: String?
    @State private var loaded = false

    public init(model: AppModel, request: BotSettingsRequest, onManageConnectors: @escaping () -> Void = {},
                onDelete: @escaping (UUID) -> Void = { _ in }) {
        self.model = model
        self.connectors = model.connectors
        self.botID = request.botID
        _tab = State(initialValue: request.tab)
        self.onManageConnectors = onManageConnectors
        self.onDelete = onDelete
    }

    private var bot: Bot? { model.bot(botID) }

    public var body: some View {
        if let bot {
            VStack(spacing: 14) {
                switch tab {
                case .general:
                    ScrollView {
                        BotGeneralForm(title: "Edit Bot", name: $name, colorHex: $colorHex, icon: $icon,
                                       messaging: $messaging, teammates: $teammates,
                                       otherBots: model.bots.filter { $0.id != botID }) {
                            ModelField(text: $modelID, appModel: model.settings.model)
                            LinkRow("Memory", value: memoryValue) { tab = .memory }
                        }
                    }
                    // On a sheet pinned to 560pt, a scroll view with no scroller looks like a clipped page.
                    .scrollIndicators(.automatic)
                case .memory:
                    pageHeader("Memory")
                    if let memory = model.memory(for: botID) {
                        MemoryPane(bot: bot, memory: memory)
                            .frame(maxHeight: .infinity, alignment: .top)
                    }
                case .connectors:
                    EmptyView()
                }
                if let error {
                    Text(error).font(.callout).foregroundStyle(MeepleTheme.danger).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                SheetFooter(onDelete: tab == .general ? { requestDelete() } : nil,
                            onCancel: { dismiss() }, onPrimary: done)
            }
            .padding(MeepleMetrics.sheetInsets)
            .frame(width: tab == .general ? MeepleMetrics.sheetWidth : MeepleMetrics.wideSheetWidth)
            .frame(minHeight: tab == .general ? 560 : 520, idealHeight: 600)
            .background(MeepleTheme.window)
            .foregroundStyle(MeepleTheme.text)
            .onAppear { load(bot) }
        }
    }

    private var memoryValue: String {
        let n = model.memory(for: botID)?.notes.count ?? 0
        return n == 1 ? "1 note" : "\(n) notes"
    }

    private func pageHeader(_ title: String) -> some View {
        HStack(spacing: 8) {
            Button { tab = .general } label: {
                Label("Edit Bot", systemImage: "chevron.left")
            }
            .buttonStyle(MeepleQuietButtonStyle())
            Spacer()
            Text(title).font(.system(size: MeepleFont.title, weight: .semibold))
            Spacer()
            BotAvatar(colorHex: colorHex, icon: icon, size: 24).frame(width: 80, alignment: .trailing)
        }
    }

    private func load(_ bot: Bot) {
        guard !loaded else { return }
        loaded = true
        name = bot.name; job = bot.job; colorHex = bot.colorHex; icon = bot.icon
        teammates = Set(bot.allowedTeammates)
        messaging = !teammates.isEmpty
        modelID = bot.model ?? ""
    }

    /// Teammates actually saved: none when "Message other bots" is off.
    private var effectiveTeammates: Set<UUID> { messaging ? teammates : [] }

    private var isDirty: Bool {
        guard let bot else { return false }
        return name != bot.name || job != bot.job || colorHex != bot.colorHex || icon != bot.icon
            || effectiveTeammates != Set(bot.allowedTeammates)
            || Bot.cleanModel(modelID) != bot.model
    }

    private func requestDelete() {
        let id = botID
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { onDelete(id) }
    }

    private func done() {
        if isDirty {
            do {
                // job: "" because the field is gone from the UI; this clears a leftover value on save
                // rather than quietly preserving text the user can no longer see.
                try model.updateBot(id: botID, name: name, job: "", colorHex: colorHex, icon: icon,
                                    allowedTeammates: model.bots.map(\.id).filter(effectiveTeammates.contains),
                                    model: modelID)
            } catch {
                self.error = error.localizedDescription
                tab = .general
                return
            }
        }
        dismiss()
    }
}
