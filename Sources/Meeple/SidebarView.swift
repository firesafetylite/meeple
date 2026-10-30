import SwiftUI
import MeepleCore
import MeepleUI

struct SidebarView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var ui: UIState

    var body: some View {
        List(selection: Binding(get: { model.selectedBotID }, set: { model.select($0) })) {
            Section("Bots") {
                ForEach(model.bots) { bot in
                    BotRow(bot: bot)
                        .tag(bot.id)
                        .contextMenu {
                            Button("Rename…") {
                                ui.renameText = bot.name
                                ui.renaming = bot.id
                            }
                            Button("Bot Settings…") { ui.open(.contextMenuSettings(bot.id)) }
                            Button("Memory…") { ui.open(.contextMenuMemory(bot.id)) }
                            Divider()
                            Button("Delete…", role: .destructive) { ui.confirmingDelete = bot.id }
                        }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if model.bots.isEmpty {
                Text("No bots yet")
                    .foregroundStyle(.secondary)
            }
        }
        .toolbar {
            ToolbarItem {
                Button {
                    if model.isPaused { model.resumeAll() } else { model.pauseAll() }
                } label: {
                    Label(model.isPaused ? "Resume All" : "Pause All",
                          systemImage: model.isPaused ? "play.circle" : "pause.circle")
                }
                .help(model.isPaused ? "Resume all bots (⇧⌘P)" : "Pause All: stop every reply and block tools (⇧⌘P)")
            }
            ToolbarItem {
                Button { ui.teamFeed = TeamFeedRequest(focus: nil) } label: {
                    Label("Team Feed", systemImage: "person.2.wave.2")
                }
                .help("Team feed: every message between bots (⇧⌘T)")
            }
            ToolbarItem {
                Button { ui.editor = .create } label: {
                    Label("New Bot", systemImage: "plus")
                }
                .help("New Bot (⌘N)")
            }
        }
    }
}

struct BotRow: View {
    let bot: Bot

    var body: some View {
        HStack(spacing: 10) {
            BotAvatar(bot: bot, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(bot.name)
                    .fontWeight(bot.hasUnread ? .semibold : .regular)
                    .lineLimit(1)
                if !bot.job.isEmpty {
                    Text(bot.job)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if bot.hasUnread {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 8, height: 8)
                    .accessibilityLabel("Unread")
            }
        }
        .padding(.vertical, 2)
    }
}
