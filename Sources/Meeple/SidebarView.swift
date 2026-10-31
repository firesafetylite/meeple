import SwiftUI
import MeepleCore
import MeepleUI

/// 232pt sidebar: window buttons area, search, Bots list, Team Feed, New Bot.
struct SidebarView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var ui: UIState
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
                        BotRow(bot: bot, chat: model.chat(for: bot.id), selected: ui.teamFeed == nil && model.selectedGroupID == nil && bot.id == model.selectedBotID) { ui.teamFeed = nil; model.select(bot.id) }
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
                    Text("Group Chats")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MeepleTheme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 4)
                    ForEach(model.groups) { group in
                        GroupRow(group: group, bots: model.bots,
                                 selected: ui.teamFeed == nil && model.selectedGroupID == group.id) {
                            ui.teamFeed = nil
                            model.selectGroup(group.id)
                        }
                        .contextMenu {
                            Button("Edit Group…") { ui.groupEditor = .edit(group.id) }
                        }
                    }
                    Button { ui.groupEditor = .create } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "person.3").font(.system(size: 14)).frame(width: 36)
                            Text("New Group Chat")
                            Spacer()
                        }
                        .foregroundStyle(MeepleTheme.muted)
                        .padding(.horizontal, 10)
                        .frame(height: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.bots.count < 2)
                    .help(model.bots.count < 2 ? "Make two bots first" : "New Group Chat (⇧⌘N)")
                    Button { ui.teamFeed = TeamFeedRequest(focus: nil) } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "text.alignleft").font(.system(size: 15)).frame(width: 36)
                            Text("Team Feed").foregroundStyle(MeepleTheme.text)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 44)
                        .background(RoundedRectangle(cornerRadius: 10).fill(ui.teamFeed != nil ? MeepleTheme.selection : Color.clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Every message between bots (⇧⌘T)")
                    Button { ui.editor = .create } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "plus").font(.system(size: 15)).frame(width: 36)
                            Text("New Bot")
                            Spacer()
                        }
                        .foregroundStyle(MeepleTheme.muted)
                        .padding(.horizontal, 10)
                        .frame(height: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("New Bot (⌘N)")
                }
                .padding(.horizontal, 10)
            }
            .scrollIndicators(.never)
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
}

/// The row's face and dot watch the bot's chat so they wake up while it works.
struct LiveBotAvatar: View {
    let bot: Bot
    @ObservedObject var chat: ChatViewModel
    var body: some View {
        BotAvatar(bot: bot, size: 36, awake: chat.isStreaming || chat.isWaitingForApproval)
            .overlay(alignment: .bottomTrailing) {
                StatusDot(awake: chat.isStreaming || chat.isWaitingForApproval, size: 9)
                    .overlay(Circle().strokeBorder(MeepleTheme.sidebar, lineWidth: 2))
                    .offset(x: 3, y: 3)
            }
    }
}

struct BotRow: View {
    let bot: Bot
    let chat: ChatViewModel?
    let selected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 9) {
                if let chat { LiveBotAvatar(bot: bot, chat: chat) } else { BotAvatar(bot: bot, size: 36, awake: false) }
                Text(bot.name)
                    .font(.system(size: 14, weight: .medium))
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
            .padding(.horizontal, 10)
            .frame(height: 54)
            .background(RoundedRectangle(cornerRadius: 10).fill(selected ? MeepleTheme.selection : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}


struct GroupRow: View {
    let group: GroupChat
    let bots: [Bot]
    let selected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 9) {
                ZStack {
                    ForEach(Array(group.memberIDs.compactMap { id in bots.first { $0.id == id } }.prefix(3).enumerated()), id: \.offset) { i, bot in
                        BotAvatar(bot: bot, size: 22, awake: nil)
                            .overlay(Circle().strokeBorder(MeepleTheme.sidebar, lineWidth: 1.5))
                            .offset(x: CGFloat(i - 1) * 7, y: CGFloat(i % 2 == 0 ? -4 : 4))
                    }
                }
                .frame(width: 36, height: 36)
                Text(group.name)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                    .foregroundStyle(MeepleTheme.text)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 10)
            .frame(height: 48)
            .background(RoundedRectangle(cornerRadius: 10).fill(selected ? MeepleTheme.selection : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
