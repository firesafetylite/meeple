import SwiftUI
import MeepleCore
import MeepleUI

/// Right-hand Team Activity panel (264pt): recent bot-to-bot messages, newest first.
struct TeamActivityPanel: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var ui: UIState
    @ObservedObject var router: TeamRouter
    @AppStorage("meeple.teamPanelHidden") private var hidden = false

    var body: some View {
        let recent = Array(router.log.suffix(60).reversed())
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Team Activity").font(.system(size: 14, weight: .semibold))
                Spacer()
                Button { ui.teamFeed = TeamFeedRequest(focus: nil) } label: { Text("See All") }
                    .buttonStyle(MeepleQuietButtonStyle())
                    .help("Team feed: every message between bots (⇧⌘T)")
                Button { hidden = true } label: { Image(systemName: "sidebar.right") }
                    .buttonStyle(MeepleQuietButtonStyle())
                    .help("Hide Team Activity (⌥⌘T, or the button at the top right of a chat, brings it back)")
            }
            .padding(.horizontal, 16)
            .frame(height: MeepleMetrics.headerHeight)
            Hairline()
            if recent.isEmpty {
                Text("No messages between bots yet.")
                    .font(.system(size: 12))
                    .foregroundStyle(MeepleTheme.muted)
                    .padding(16)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(recent) { msg in
                            Button { ui.teamFeed = TeamFeedRequest(focus: msg.taskID) } label: {
                                ActivityRow(message: msg, bot: model.bot(msg.fromBotID))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
                .scrollIndicators(.never)
            }
        }
        .background(MeepleTheme.window)
    }
}

private struct ActivityRow: View {
    let message: TeamMessage
    let bot: Bot?

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            if let bot { BotAvatar(bot: bot, size: 24) } else {
                BotAvatar(colorHex: BotPalette.offWhite, icon: MeepleIcon.default.string, size: 24)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(headline).font(.system(size: 12.5)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(message.date, style: .time)
                        .font(.system(size: 11)).foregroundStyle(MeepleTheme.muted)
                }
                Text(message.text)
                    .font(.system(size: 12))
                    .foregroundStyle(message.kind == .blocked ? MeepleTheme.danger : MeepleTheme.muted)
                    .lineLimit(2)
            }
        }
        .contentShape(Rectangle())
    }

    private var headline: AttributedString {
        if message.kind == .blocked {
            var s = AttributedString("Stopped")
            s.font = .system(size: 12.5, weight: .semibold)
            return s
        }
        var a = AttributedString(message.fromName); a.font = .system(size: 12.5, weight: .semibold)
        var b = AttributedString(message.toName); b.font = .system(size: 12.5, weight: .semibold)
        return a + AttributedString(" to ") + b
    }
}
