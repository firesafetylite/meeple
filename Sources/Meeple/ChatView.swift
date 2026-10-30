import SwiftUI
import MeepleCore

struct ChatView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var chat: ChatViewModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !model.hasAPIKey && ProcessInfo.processInfo.environment["MEEPLE_FAKE_PROVIDER"] != "1" {
                apiKeyBanner
            }
            messagesList
            Divider()
            composer
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            BotAvatar(colorHex: chat.bot.colorHex, icon: chat.bot.icon, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(chat.bot.name).font(.headline)
                if !chat.bot.job.isEmpty {
                    Text(chat.bot.job).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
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
                        MessageBubble(message: message, tint: Color(hex: chat.bot.colorHex))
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
            if chat.isStreaming {
                Button { chat.stop() } label: { Image(systemName: "stop.circle.fill").font(.title2) }
                    .buttonStyle(.plain)
                    .help("Stop")
            } else {
                Button { chat.send() } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
            Text(message.content.isEmpty ? "…" : message.content)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 12).fill(background))
                .foregroundStyle(message.isError ? Color.red : Color.primary)
            if message.role != .user { Spacer(minLength: 60) }
        }
    }

    private var background: Color {
        if message.isError { return Color.red.opacity(0.1) }
        return message.role == .user ? tint.opacity(0.22) : Color.secondary.opacity(0.12)
    }
}
