import SwiftUI
import MeepleCore
import MeepleUI

/// Shows commands to pick from while the user types "/" at the start of a message.
///
/// Deliberately the same shape as `MentionPicker`: a list appears above the box, clicking completes the
/// word. Commands are only offered at the very start of the draft, because that's the only place they're
/// treated as commands.
struct CommandPicker: View {
    @Binding var draft: String

    var body: some View {
        let options = CommandQuery.matches(in: draft)
        if !options.isEmpty {
            VStack(spacing: 2) {
                ForEach(Array(options.enumerated()), id: \.element.command) { index, option in
                    Button {
                        draft = CommandQuery.complete(draft, with: option.command)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "terminal")
                                .font(.system(size: 12))
                                .foregroundStyle(MeepleTheme.muted)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(option.command.usage)
                                    .font(.system(size: MeepleFont.field, weight: .medium, design: .monospaced))
                                Text(option.command.summary)
                                    .font(.system(size: MeepleFont.caption))
                                    .foregroundStyle(MeepleTheme.muted)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if index == 0 {
                                Text("Return")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(MeepleTheme.muted)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(MeepleTheme.selection))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .background(RoundedRectangle(cornerRadius: MeepleMetrics.cardRadius).fill(MeepleTheme.field))
            .overlay(RoundedRectangle(cornerRadius: MeepleMetrics.cardRadius).strokeBorder(MeepleTheme.hairline))
            .modifier(ChatColumn())
        }
    }
}
