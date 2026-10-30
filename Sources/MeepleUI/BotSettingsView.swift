import SwiftUI
import MeepleCore

/// The Model row: shows the app-wide model and opens Settings (there is no per-bot model).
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
        .help("All bots use the model set in Meeple Settings.")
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

    private var connectorSummary: String {
        let names = connectors.connectors.filter { $0.allowedBotIDs.contains(botID) }.map(\.name)
        return names.isEmpty ? "None" : names.joined(separator: ", ")
    }

    public var body: some View {
        if let bot {
            VStack(spacing: 14) {
                switch tab {
                case .general:
                    ScrollView {
                        BotGeneralForm(title: "Edit Bot", name: $name, job: $job, colorHex: $colorHex, icon: $icon,
                                       messaging: $messaging, teammates: $teammates,
                                       otherBots: model.bots.filter { $0.id != botID }) {
                            ModelRow(modelName: model.settings.model)
                            LinkRow("Connectors", value: connectorSummary) { tab = .connectors }
                            LinkRow("Memory", value: memoryValue) { tab = .memory }
                        }
                    }
                    .scrollIndicators(.never)
                case .memory:
                    pageHeader("Memory")
                    if let memory = model.memory(for: botID) {
                        MemoryPane(bot: bot, memory: memory)
                            .frame(maxHeight: .infinity, alignment: .top)
                    }
                case .connectors:
                    pageHeader("Connectors")
                    connectorsPane(bot).frame(maxHeight: .infinity, alignment: .top)
                }
                if let error {
                    Text(error).font(.callout).foregroundStyle(MeepleTheme.danger).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                SheetFooter(onDelete: tab == .general ? { requestDelete() } : nil,
                            onCancel: { dismiss() }, onPrimary: done)
            }
            .padding(EdgeInsets(top: 16, leading: 22, bottom: 14, trailing: 22))
            .frame(width: tab == .general ? 420 : 480)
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
            Text(title).font(.system(size: 15, weight: .semibold))
            Spacer()
            BotAvatar(colorHex: colorHex, icon: icon, size: 24).frame(width: 80, alignment: .trailing)
        }
    }

    private func connectorsPane(_ bot: Bot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Which connectors \(bot.name) may use.").foregroundStyle(MeepleTheme.muted)
            if connectors.connectors.isEmpty {
                Text("No connectors yet").foregroundStyle(MeepleTheme.muted)
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
            } else {
                FormGroup {
                    ForEach(connectors.connectors) { c in
                        SwitchRow(c.name, caption: "\(c.tools.count) tools\(c.enabled ? "" : " · off")", isOn: Binding(
                            get: { c.allowedBotIDs.contains(botID) },
                            set: { on in
                                do { try connectors.setAllowed(c.id, botID: botID, on); error = nil }
                                catch { self.error = error.localizedDescription }
                            }))
                    }
                }
            }
            Button("Manage Connectors…") { dismiss(); onManageConnectors() }
                .buttonStyle(MeepleButtonStyle())
        }
    }

    private func load(_ bot: Bot) {
        guard !loaded else { return }
        loaded = true
        name = bot.name; job = bot.job; colorHex = bot.colorHex; icon = bot.icon
        teammates = Set(bot.allowedTeammates)
        messaging = !teammates.isEmpty
    }

    /// Teammates actually saved: none when "Message other bots" is off.
    private var effectiveTeammates: Set<UUID> { messaging ? teammates : [] }

    private var isDirty: Bool {
        guard let bot else { return false }
        return name != bot.name || job != bot.job || colorHex != bot.colorHex || icon != bot.icon
            || effectiveTeammates != Set(bot.allowedTeammates)
    }

    private func requestDelete() {
        let id = botID
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { onDelete(id) }
    }

    private func done() {
        if isDirty {
            do {
                try model.updateBot(id: botID, name: name, job: job, colorHex: colorHex, icon: icon,
                                    allowedTeammates: model.bots.map(\.id).filter(effectiveTeammates.contains))
            } catch {
                self.error = error.localizedDescription
                tab = .general
                return
            }
        }
        dismiss()
    }
}
