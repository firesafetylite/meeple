import SwiftUI
import MeepleCore
import MeepleUI

/// Bot-to-bot conversations, one per task: a list with a summary title for each, and a chat to read.
struct TeamFeedView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var router: TeamRouter
    let focus: UUID?
    @State private var selected: UUID?
    @State private var didApplyFocus = false

    var body: some View {
        let threads = router.threads
        Group {
            if let id = selected, let thread = threads.first(where: { $0.taskID == id }) {
                ConversationView(thread: thread) { selected = nil }
            } else {
                list(threads)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MeepleTheme.window)
        .foregroundStyle(MeepleTheme.text)
        .onAppear {
            if !didApplyFocus { selected = focus; didApplyFocus = true }
        }
        .onChange(of: focus) { _, new in if let new { selected = new } }
    }

    private func list(_ threads: [TeamThread]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Team Feed")
                .font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 18)
                .frame(height: MeepleMetrics.headerHeight, alignment: .leading)
            Hairline()
            if threads.isEmpty {
                Text("No conversations between bots yet. Give a bot allowed teammates in its edit sheet.")
                    .foregroundStyle(MeepleTheme.muted)
                    .multilineTextAlignment(.center)
                    .padding(40)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(threads) { thread in
                            Button { selected = thread.taskID } label: {
                                ThreadRow(thread: thread)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: ChatLayout.columnWidth)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

private enum FeedText {
    /// A short summary title from the request that started the conversation.
    static func summary(_ thread: TeamThread) -> String {
        let first = thread.exchanges.first?.request ?? thread.blocked.first
        let text = (first?.text ?? "Conversation").trimmingCharacters(in: .whitespacesAndNewlines)
        var line = text.split(separator: "\n").first.map(String.init) ?? text
        for stop in [". ", "! ", "? "] {
            if let r = line.range(of: stop), line.distance(from: line.startIndex, to: r.lowerBound) > 12 {
                line = String(line[..<r.lowerBound])
            }
        }
        line = line.trimmingCharacters(in: .whitespaces)
        if line.count > 60 { line = String(line.prefix(57)) + "…" }
        return line.isEmpty ? "Conversation" : line
    }

    static func people(_ thread: TeamThread) -> String {
        var names: [String] = []
        for m in thread.exchanges.flatMap({ [$0.request] + ($0.reply.map { [$0] } ?? []) }) + thread.blocked {
            for n in [m.fromName, m.toName] where !n.isEmpty && !names.contains(n) { names.append(n) }
        }
        if names.count <= 2 { return names.joined(separator: " and ") }
        return names.prefix(2).joined(separator: ", ") + " +\(names.count - 2)"
    }

    static func status(_ thread: TeamThread) -> (String, Color) {
        switch thread.status {
        case .waiting: return ("Waiting for a reply", Color(red: 0.85, green: 0.62, blue: 0.20))
        case .done: return ("Replied", Color(red: 0.40, green: 0.75, blue: 0.50))
        case .stopped: return ("Stopped", MeepleTheme.danger)
        }
    }
}

private struct ThreadRow: View {
    let thread: TeamThread

    var body: some View {
        let (label, color) = FeedText.status(thread)
        let count = thread.exchanges.reduce(0) { $0 + ($1.reply == nil ? 1 : 2) } + thread.blocked.count
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 15))
                .foregroundStyle(MeepleTheme.muted)
                .frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(FeedText.summary(thread))
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(FeedText.people(thread))
                    .font(.system(size: 12))
                    .foregroundStyle(MeepleTheme.text.opacity(0.65))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Circle().fill(color).frame(width: 6, height: 6)
                    Text("\(label) · \(count) message\(count == 1 ? "" : "s") · \(thread.updatedAt.formatted(.dateTime.month().day().hour().minute()))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(MeepleTheme.text.opacity(0.65))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(MeepleTheme.muted)
                .padding(.top, 6)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(MeepleTheme.field))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(MeepleTheme.hairline))
        .contentShape(RoundedRectangle(cornerRadius: 14))
    }
}

private struct ConversationView: View {
    let thread: TeamThread
    let back: () -> Void

    private var messages: [TeamMessage] {
        (thread.exchanges.flatMap { [$0.request] + ($0.reply.map { [$0] } ?? []) } + thread.blocked)
            .sorted { $0.date < $1.date }
    }

    var body: some View {
        let starter = thread.exchanges.first?.request.fromBotID
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button(action: back) {
                    Label("Team Feed", systemImage: "chevron.left")
                }
                .buttonStyle(MeepleQuietButtonStyle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(FeedText.summary(thread)).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(FeedText.people(thread)).font(.system(size: 11.5)).foregroundStyle(MeepleTheme.text.opacity(0.65)).lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 18)
            .frame(height: MeepleMetrics.headerHeight)
            Hairline()
            ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, m in
                        let sameAsPrev = index > 0 && messages[index - 1].fromBotID == m.fromBotID && m.kind != .blocked
                        FeedBubble(message: m, fromStarter: m.fromBotID == starter, showName: !sameAsPrev)
                            .padding(.top, index == 0 || sameAsPrev ? 0 : 10)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .frame(maxWidth: ChatLayout.columnWidth)
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity)
            }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: messages.count) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }
}

private struct FeedBubble: View {
    let message: TeamMessage
    let fromStarter: Bool
    let showName: Bool

    var body: some View {
        if message.kind == .blocked {
            Label(message.text, systemImage: "exclamationmark.octagon")
                .font(.system(size: 12))
                .foregroundStyle(MeepleTheme.danger)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        } else {
            VStack(alignment: fromStarter ? .trailing : .leading, spacing: 4) {
                if showName {
                    Text(message.fromName)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(MeepleTheme.muted)
                        .padding(.horizontal, 6)
                }
                HStack {
                    if fromStarter { Spacer(minLength: 50) }
                    MarkdownText(message.text, color: fromStarter ? MeepleTheme.onAccent : MeepleTheme.text,
                                 codeBackground: (fromStarter ? MeepleTheme.onAccent : MeepleTheme.text).opacity(0.1))
                        .padding(.horizontal, MeepleMetrics.bubbleH)
                        .padding(.vertical, MeepleMetrics.bubbleV)
                        .background(RoundedRectangle(cornerRadius: MeepleMetrics.bubbleRadius).fill(fromStarter ? MeepleTheme.accent : MeepleTheme.bubble))
                        .overlay(RoundedRectangle(cornerRadius: MeepleMetrics.bubbleRadius).strokeBorder(fromStarter ? Color.clear : MeepleTheme.hairline))
                        .frame(maxWidth: ChatLayout.columnWidth * 0.8, alignment: fromStarter ? .trailing : .leading)
                    if !fromStarter { Spacer(minLength: 50) }
                }
            }
            .frame(maxWidth: .infinity, alignment: fromStarter ? .trailing : .leading)
        }
    }
}
