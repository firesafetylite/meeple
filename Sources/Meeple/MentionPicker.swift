import SwiftUI
import MeepleCore
import MeepleUI

/// Shows bots to pick from while the user types "@…" at the end of a message.
struct MentionPicker: View {
    @Binding var draft: String
    let candidates: [Bot]

    var body: some View {
        let options = Mentions.activeQuery(in: draft).map { Mentions.suggestions(query: $0, among: candidates) } ?? []
        if !options.isEmpty {
            VStack(spacing: 1) {
                ForEach(options.prefix(6)) { bot in
                    Button { draft = Mentions.complete(draft, with: bot) } label: {
                        HStack(spacing: 9) {
                            BotAvatar(bot: bot, size: 24, awake: nil)
                            Text(bot.name).font(.system(size: 13.5, weight: .medium))
                            if !bot.job.isEmpty {
                                Text(bot.job).font(.system(size: 12)).foregroundStyle(MeepleTheme.muted).lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 10).frame(height: 34)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 12).fill(MeepleTheme.field))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(MeepleTheme.hairline))
            .frame(maxWidth: ChatLayout.columnWidth)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
        }
    }
}
