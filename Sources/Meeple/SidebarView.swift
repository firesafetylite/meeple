import SwiftUI
import MeepleCore
import MeepleUI

/// 232pt sidebar: window buttons area, search, Bots list, Team Feed, New Bot.
struct SidebarView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var ui: UIState
    @Environment(\.openWindow) private var openWindow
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
                .padding(.bottom, 6)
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
                                Button(bot.paused ? "Resume \(bot.name)" : "Pause \(bot.name)") {
                                    do { try model.setBotPaused(bot.id, !bot.paused) }
                                    catch { model.errorMessage = error.localizedDescription }
                                }
                                Divider()
                                Button("Delete…", role: .destructive) { ui.confirmingDelete = bot.id }
                            }
                    }
                    if model.bots.isEmpty {
                        Text("No bots yet")
                            .foregroundStyle(MeepleTheme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                    }
                    if !model.groups.isEmpty {
                        Text("Group Chats")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(MeepleTheme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 6)
                    }
                    ForEach(model.groups) { group in
                        GroupRow(group: group, bots: model.bots, chat: model.groupChat(for: group.id),
                                 selected: ui.teamFeed == nil && model.selectedGroupID == group.id) {
                            ui.teamFeed = nil
                            model.selectGroup(group.id)
                        }
                        .contextMenu {
                            Button("Edit Group…") { ui.groupEditor = .edit(group.id) }
                        }
                    }
                }
                .padding(.horizontal, 10)
            }
            .scrollIndicators(.never)
            footer
        }
        .background(MeepleTheme.sidebar)
    }

    /// Always-visible actions at the bottom, so they never scroll away behind a long list.
    private var footer: some View {
        VStack(spacing: 1) {
            Hairline().padding(.bottom, 6)
            FooterRow(icon: "text.alignleft", title: "Team Feed", selected: ui.teamFeed != nil, help: "Every message between bots (⇧⌘T)") {
                ui.teamFeed = TeamFeedRequest(focus: nil)
            }
            FooterRow(icon: "list.bullet.rectangle", title: "Activity Log", help: "Tool runs, approvals and bot messages (⇧⌘L)") {
                openWindow(id: "activity")
            }
            FooterRow(icon: "person.3", title: "New Group Chat", help: model.bots.count < 2 ? "Make two bots first" : "New Group Chat (⇧⌘N)") {
                ui.groupEditor = .create
            }
            .disabled(model.bots.count < 2)
            FooterRow(icon: "plus", title: "New Bot", help: "New Bot (⌘N)") { ui.editor = .create }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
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
    @EnvironmentObject var model: AppModel
    var body: some View {
        let busy = chat.isStreaming || chat.isWaitingForApproval || model.groupTypingBots.contains(bot.id)
        BotAvatar(bot: bot, size: 36, awake: busy)
            .overlay(alignment: .bottomTrailing) {
                StatusDot(awake: busy, size: 9)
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
            // A little extra room after the head so its sway and lean never touch the name.
            HStack(spacing: 12) {
                if let chat { LiveBotAvatar(bot: bot, chat: chat) } else { BotAvatar(bot: bot, size: 36, awake: false) }
                Text(bot.name)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(MeepleTheme.text)
                Spacer(minLength: 4)
                if bot.paused {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(MeepleTheme.muted)
                        .help("\(bot.name) is paused")
                        .accessibilityLabel("Paused")
                }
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


/// One bottom action: same icon column and height as every other.
struct FooterRow: View {
    let icon: String
    let title: String
    var selected = false
    var help = ""
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon).font(.system(size: 14)).frame(width: 36)
                Text(title).font(.system(size: 14, weight: .medium))
                Spacer()
            }
            .foregroundStyle(selected ? MeepleTheme.text : MeepleTheme.muted)
            .opacity(enabled ? 1 : 0.5)
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 10).fill(selected ? MeepleTheme.selection : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Members' faces packed into a 36pt square: two on a diagonal, three in a triangle, four in a grid.
struct GroupAvatarCluster: View {
    let members: [Bot]
    /// Bots writing a reply right now show awake.
    var typing: [UUID] = []

    var body: some View {
        let shown = Array(members.prefix(4))
        let extra = members.count - 4
        let size: CGFloat = shown.count <= 2 ? 20 : (shown.count == 3 ? 17 : 16)
        let spots: [CGPoint] = {
            switch shown.count {
            case 0, 1: return [.zero]
            case 2: return [CGPoint(x: -8, y: -5), CGPoint(x: 8, y: 5)]
            case 3: return [CGPoint(x: 0, y: -9), CGPoint(x: -9, y: 8), CGPoint(x: 9, y: 8)]
            default: return [CGPoint(x: -9, y: -9), CGPoint(x: 9, y: -9), CGPoint(x: -9, y: 9), CGPoint(x: 9, y: 9)]
            }
        }()
        ZStack {
            ForEach(Array(shown.enumerated()), id: \.offset) { i, bot in
                Group {
                    if i == 3 && extra > 0 {
                        Text("+\(extra + 1)").font(.system(size: 8, weight: .bold)).foregroundStyle(MeepleTheme.text)
                            .frame(width: size, height: size).background(Circle().fill(MeepleTheme.selection))
                    } else {
                        BotAvatar(bot: bot, size: size, awake: typing.contains(bot.id) ? true : nil)
                    }
                }
                .offset(x: spots[i].x, y: spots[i].y)
            }
        }
        .frame(width: 36, height: 36)
    }
}

/// The group's avatars, awake while their bots reply.
struct LiveGroupCluster: View {
    let members: [Bot]
    @ObservedObject var chat: GroupChatViewModel

    var body: some View { GroupAvatarCluster(members: members, typing: chat.typing) }
}

struct GroupRow: View {
    let group: GroupChat
    let bots: [Bot]
    var chat: GroupChatViewModel?
    let selected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            // A little extra room after the head so its sway and lean never touch the name.
            HStack(spacing: 12) {
                let members = group.memberIDs.compactMap { id in bots.first { $0.id == id } }
                if let chat { LiveGroupCluster(members: members, chat: chat) } else { GroupAvatarCluster(members: members) }
                Text(group.name)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                    .foregroundStyle(MeepleTheme.text)
                Spacer(minLength: 4)
                if group.hasUnread {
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
