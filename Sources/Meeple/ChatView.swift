import SwiftUI
import MeepleCore
import MeepleUI

struct ChatView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var ui: UIState
    @ObservedObject var chat: ChatViewModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !model.hasAPIKey && ProcessInfo.processInfo.environment["MEEPLE_FAKE_PROVIDER"] != "1" {
                apiKeyBanner
            }
            if model.isPaused { pausedBanner } else if chat.isPaused { botPausedBanner }
            messagesList
            Divider()
            composer
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            BotAvatar(bot: chat.bot, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(chat.bot.name).font(.headline)
                if !chat.bot.job.isEmpty {
                    Text(chat.bot.job).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            Button { ui.open(.chatHeaderMemory(chat.bot.id)) } label: {
                Label("\(chat.memory.notes.count)", systemImage: "brain")
            }
            .help("See and edit what \(chat.bot.name) remembers")
            Button { ui.open(.chatHeaderSettings(chat.bot.id)) } label: {
                Image(systemName: "gearshape")
            }
            .help("\(chat.bot.name) settings")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(LinearGradient(colors: [Color(hex: chat.bot.colorHex).opacity(0.14), .clear],
                                   startPoint: .leading, endPoint: .trailing))
    }

    private var apiKeyBanner: some View {
        HStack {
            Image(systemName: "key.fill")
            Text("Add your xAI API key to start chatting.")
            Spacer()
            SettingsLink { Text("Open Settings") }
        }
        .font(.callout)
        .padding(10)
        .background(Color.yellow.opacity(0.18))
    }

    private var pausedBanner: some View {
        HStack {
            Image(systemName: "pause.circle.fill")
            Text("Meeple is paused. Nothing streams and no tools run.")
            Spacer()
            Button("Resume All") { model.resumeAll() }
        }
        .font(.callout)
        .padding(10)
        .background(Color.orange.opacity(0.18))
    }

    private var botPausedBanner: some View {
        HStack {
            Image(systemName: "pause.circle.fill")
            Text(chat.pauseReason ?? "\(chat.bot.name) is paused.")
            Spacer()
            Button("Resume \(chat.bot.name)") { model.resumeBot(chat.bot.id) }
        }
        .font(.callout)
        .padding(10)
        .background(Color.orange.opacity(0.18))
    }

    private var messagesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if chat.messages.isEmpty {
                        Text("Say hello to \(chat.bot.name).")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    }
                    ForEach(chat.messages) { message in
                        Group {
                            if message.kind == .approval {
                                ApprovalCard(message: message, chat: chat)
                            } else if message.kind == .notice {
                                NoticeRow(message: message) { task in ui.teamFeed = TeamFeedRequest(focus: task) }
                            } else if message.isFromBot {
                                BotMessageRow(message: message)
                            } else if message.role == .tool {
                                ToolResultRow(message: message)
                            } else {
                                MessageBubble(message: message, tint: Color(hex: chat.bot.colorHex))
                            }
                        }
                        .id(message.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(16)
            }
            .onChange(of: chat.messages) { _, _ in
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message \(chat.bot.name)", text: $chat.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.3)))
                .onSubmit { chat.send() }
                .disabled(chat.isPaused)
            if chat.isStreaming {
                Button { chat.stop() } label: { Image(systemName: "stop.circle.fill").font(.title2) }
                    .buttonStyle(.plain)
                    .help("Stop")
            } else {
                Button { chat.send() } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(chat.isPaused || chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Send (Return)")
            }
        }
        .padding(12)
    }
}

struct MessageBubble: View {
    let message: ChatMessage
    let tint: Color

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 60) }
            VStack(alignment: .leading, spacing: 4) {
                if !message.content.isEmpty || message.toolCalls == nil {
                    bubble
                }
                if let calls = message.toolCalls, !calls.isEmpty {
                    Label("Asked to use: " + calls.map(\.name).joined(separator: ", "), systemImage: "wrench.and.screwdriver")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if message.role != .user { Spacer(minLength: 60) }
        }
    }

    private var bubble: some View {
            Text(message.content.isEmpty ? "…" : message.content)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 12).fill(background))
                .foregroundStyle(message.isError ? Color.red : Color.primary)
    }

    private var background: Color {
        if message.isError { return Color.red.opacity(0.1) }
        return message.role == .user ? tint.opacity(0.22) : Color.secondary.opacity(0.12)
    }
}

/// A tool's result, shown small and quiet.
struct ToolResultRow: View {
    let message: ChatMessage

    var body: some View {
        Label {
            Text("\(message.toolName ?? "tool"): \(message.content)")
                .textSelection(.enabled)
                .lineLimit(4)
        } icon: {
            Image(systemName: "gearshape")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.leading, 4)
    }
}

/// Asks the user before a risky tool runs. Only these buttons can approve; nothing the model or
/// a bot writes can.
struct ApprovalCard: View {
    let message: ChatMessage
    @ObservedObject var chat: ChatViewModel

    var body: some View {
        let info = message.approval
        let pending = info?.status == .pending && chat.pendingApprovalIDs.contains(message.id)
        VStack(alignment: .leading, spacing: 8) {
            Label("\(chat.bot.name) wants to use “\(info?.toolName ?? "a tool")”", systemImage: "hand.raised.fill")
                .font(.headline)
            Text(info?.summary ?? "")
                .font(.callout)
                .textSelection(.enabled)
            if pending {
                HStack {
                    Button("Deny", role: .cancel) { chat.deny(message.id) }
                    Button("Approve") { chat.approve(message.id) }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                Text(info?.status.label ?? "")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(info?.status == .approved ? Color.green : Color.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: 460, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(pending ? 0.16 : 0.07)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.orange.opacity(0.5)))
    }
}

/// A small line for the user: a hand-off, a limit, a pause. Links to the Team feed thread.
struct NoticeRow: View {
    let message: ChatMessage
    let openThread: (UUID) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.branch")
            Text(message.content).textSelection(.enabled).lineLimit(3)
            if let task = message.team?.taskID {
                Button("View thread") { openThread(task) }
                    .buttonStyle(.link)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.leading, 4)
    }
}

/// A message another bot sent through the router. Clearly not from the user.
struct BotMessageRow: View {
    let message: ChatMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("From bot \(message.team?.otherBotName ?? "?") — not from you", systemImage: "person.2")
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            Text(message.content)
                .textSelection(.enabled)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }
}
