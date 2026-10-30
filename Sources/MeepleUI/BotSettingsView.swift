import SwiftUI
import MeepleCore

/// One bot's own settings: General, Memory, Connectors.
public struct BotSettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var connectors: ConnectorManager
    let botID: UUID
    @State var tab: BotSettingsTab
    let onManageConnectors: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var job = ""
    @State private var colorHex = BotPalette.defaultHex
    @State private var icon = BotIcons.defaultIcon
    @State private var teammates: Set<UUID> = []
    @State private var error: String?
    @State private var loaded = false

    public init(model: AppModel, request: BotSettingsRequest, onManageConnectors: @escaping () -> Void = {}) {
        self.model = model
        self.connectors = model.connectors
        self.botID = request.botID
        _tab = State(initialValue: request.tab)
        self.onManageConnectors = onManageConnectors
    }

    private var bot: Bot? { model.bot(botID) }

    public var body: some View {
        if let bot {
            VStack(spacing: 0) {
                header(bot)
                Divider()
                Group {
                    switch tab {
                    case .general:
                        ScrollView {
                            BotGeneralForm(name: $name, job: $job, colorHex: $colorHex, icon: $icon,
                                           teammates: $teammates, otherBots: model.bots.filter { $0.id != botID })
                                .padding(20)
                        }
                    case .memory:
                        if let memory = model.memory(for: botID) {
                            MemoryPane(bot: bot, memory: memory).padding(20)
                        }
                    case .connectors:
                        connectorsPane(bot).padding(20)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                Divider()
                HStack {
                    if let error { Text(error).font(.callout).foregroundStyle(.red).lineLimit(2) }
                    Spacer()
                    Button("Done", action: done)
                        .keyboardShortcut(.cancelAction)
                        .buttonStyle(.borderedProminent)
                        .tint(Color(hex: bot.colorHex))
                }
                .padding(12)
            }
            .frame(width: 580, height: 560)
            .onAppear { load(bot) }
        }
    }

    private func header(_ bot: Bot) -> some View {
        let tint = Color(hex: tab == .general ? colorHex : bot.colorHex)
        return VStack(spacing: 12) {
            HStack(spacing: 12) {
                BotAvatar(colorHex: tab == .general ? colorHex : bot.colorHex,
                          icon: tab == .general ? icon : bot.icon, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(bot.name).font(.title3.bold())
                    Text("Bot settings").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            Picker("", selection: $tab) {
                ForEach(BotSettingsTab.allCases) { t in Label(t.title, systemImage: t.symbol).tag(t) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        .padding(16)
        .background(LinearGradient(colors: [tint.opacity(0.18), tint.opacity(0.03)], startPoint: .top, endPoint: .bottom))
    }

    private func connectorsPane(_ bot: Bot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Which connectors \(bot.name) may use.").font(.callout).foregroundStyle(.secondary)
            if connectors.connectors.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "point.3.connected.trianglepath.dotted").font(.largeTitle).foregroundStyle(.secondary)
                    Text("No connectors yet").font(.headline)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 24)
            } else {
                ForEach(connectors.connectors) { c in
                    Toggle(isOn: Binding(
                        get: { c.allowedBotIDs.contains(botID) },
                        set: { on in
                            do { try connectors.setAllowed(c.id, botID: botID, on); error = nil }
                            catch { self.error = error.localizedDescription }
                        })) {
                        VStack(alignment: .leading) {
                            Text(c.name)
                            Text("\(c.tools.count) tools\(c.enabled ? "" : " · off")").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                }
            }
            Button("Manage Connectors…") { dismiss(); onManageConnectors() }
        }
    }

    private func load(_ bot: Bot) {
        guard !loaded else { return }
        loaded = true
        name = bot.name; job = bot.job; colorHex = bot.colorHex; icon = bot.icon
        teammates = Set(bot.allowedTeammates)
    }

    private var isDirty: Bool {
        guard let bot else { return false }
        return name != bot.name || job != bot.job || colorHex != bot.colorHex || icon != bot.icon
            || teammates != Set(bot.allowedTeammates)
    }

    private func done() {
        if isDirty {
            do {
                try model.updateBot(id: botID, name: name, job: job, colorHex: colorHex, icon: icon,
                                    allowedTeammates: model.bots.map(\.id).filter(teammates.contains))
            } catch {
                self.error = error.localizedDescription
                tab = .general
                return
            }
        }
        dismiss()
    }
}
