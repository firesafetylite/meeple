import SwiftUI
import MeepleCore
import MeepleUI

/// 232pt sidebar: window buttons area, search, Bots list, New Bot, Appearance.
struct SidebarView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var ui: UIState
    @AppStorage("meeple.appearance") private var appearance = AppearanceChoice.system.rawValue
    @State private var query = ""

    private var visibleBots: [Bot] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return model.bots }
        return model.bots.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.job.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Room for the window buttons (hidden title bar).
            Color.clear.frame(height: 52)
            search
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
            Text("Bots")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(MeepleTheme.muted)
                .padding(.horizontal, 20)
                .padding(.bottom, 5)
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(visibleBots) { bot in
                        BotRow(bot: bot, selected: bot.id == model.selectedBotID) { model.select(bot.id) }
                            .contextMenu {
                                Button("Rename…") {
                                    ui.renameText = bot.name
                                    ui.renaming = bot.id
                                }
                                Button("Edit Bot…") { ui.open(.contextMenuSettings(bot.id)) }
                                Button("Memory…") { ui.open(.contextMenuMemory(bot.id)) }
                                Divider()
                                Button("Delete…", role: .destructive) { ui.confirmingDelete = bot.id }
                            }
                    }
                    if model.bots.isEmpty {
                        Text("No bots yet")
                            .foregroundStyle(MeepleTheme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8).padding(.vertical, 6)
                    }
                    Button { ui.editor = .create } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "plus").font(.system(size: 13)).frame(width: 24)
                            Text("New Bot")
                            Spacer()
                        }
                        .foregroundStyle(MeepleTheme.muted)
                        .padding(.horizontal, 8)
                        .frame(height: 30)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("New Bot (⌘N)")
                }
                .padding(.horizontal, 10)
            }
            .scrollIndicators(.never)
            Hairline()
            footer
        }
        .background(MeepleTheme.sidebar)
    }

    private var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12))
            TextField("Search", text: $query)
                .textFieldStyle(.plain)
                .foregroundStyle(MeepleTheme.text)
        }
        .foregroundStyle(MeepleTheme.muted)
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 6).fill(MeepleTheme.selection))
    }

    private var footer: some View {
        HStack(spacing: 2) {
            Menu {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppearanceChoice.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Label("Appearance", systemImage: "circle.lefthalf.filled")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(MeepleQuietButtonStyle())
            .fixedSize()
            Spacer()
            Button { ui.teamFeed = TeamFeedRequest(focus: nil) } label: {
                Image(systemName: "text.alignleft")
            }
            .buttonStyle(MeepleQuietButtonStyle())
            .help("Team feed: every message between bots (⇧⌘T)")
            Button {
                if model.isPaused { model.resumeAll() } else { model.pauseAll() }
            } label: {
                Image(systemName: model.isPaused ? "play" : "pause")
            }
            .buttonStyle(MeepleQuietButtonStyle())
            .help(model.isPaused ? "Resume all bots (⇧⌘P)" : "Pause All: stop every reply and block tools (⇧⌘P)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

struct BotRow: View {
    let bot: Bot
    let selected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 9) {
                BotAvatar(bot: bot, size: 24)
                Text(bot.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(MeepleTheme.text)
                Spacer(minLength: 4)
                if bot.hasUnread {
                    // The model keeps only an unread flag, so the badge is a small lavender pill.
                    Capsule()
                        .fill(MeepleTheme.pastel)
                        .frame(width: 18, height: 10)
                        .accessibilityLabel("Unread")
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? MeepleTheme.selection : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
