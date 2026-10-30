import SwiftUI
import MeepleCore
import MeepleUI

/// Every bot-to-bot message, grouped by task: who asked whom for what, and the reply.
struct TeamFeedView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var router: TeamRouter
    let focus: UUID?

    var body: some View {
        let threads = router.threads
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Team Feed").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            if threads.isEmpty {
                Text("No messages between bots yet. Give a bot allowed teammates in its edit sheet.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(threads) { thread in
                                ThreadCard(thread: thread, highlighted: thread.taskID == focus)
                                    .id(thread.taskID)
                            }
                        }
                    }
                    .onAppear { if let focus { proxy.scrollTo(focus, anchor: .top) } }
                }
            }
        }
        .padding(20)
        .frame(width: 560, height: 520)
    }
}

private struct ThreadCard: View {
    let thread: TeamThread
    let highlighted: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(thread.title).font(.headline).lineLimit(1)
                Spacer()
                Text(statusLabel).font(.caption.bold()).foregroundStyle(statusColor)
            }
            Text(thread.startedAt.formatted(date: .abbreviated, time: .shortened))
                .font(.caption).foregroundStyle(.secondary)
            ForEach(thread.exchanges) { exchange in
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(exchange.request.fromName) → \(exchange.request.toName) (hand-off \(exchange.request.hop))")
                        .font(.caption.bold())
                    Text(exchange.request.text).textSelection(.enabled)
                    if let reply = exchange.reply {
                        Text("Reply from \(reply.fromName)").font(.caption.bold()).padding(.top, 2)
                        Text(reply.text).textSelection(.enabled).foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 6)
            }
            ForEach(thread.blocked) { note in
                Label(note.text, systemImage: "exclamationmark.octagon")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(highlighted ? 0.2 : 0.08)))
    }

    private var statusLabel: String {
        switch thread.status {
        case .waiting: return "Waiting"
        case .done: return "Replied"
        case .stopped: return "Stopped"
        }
    }

    private var statusColor: Color {
        switch thread.status {
        case .waiting: return .blue
        case .done: return .green
        case .stopped: return .orange
        }
    }
}
