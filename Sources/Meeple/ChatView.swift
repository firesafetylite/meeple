import SwiftUI
import MeepleCore
import MeepleUI

struct ChatView: View {
    @State private var botMessagesExpanded = false
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var ui: UIState
    @ObservedObject var chat: ChatViewModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            if !model.hasAPIKey && ProcessInfo.processInfo.environment["MEEPLE_FAKE_PROVIDER"] != "1" {
                apiKeyBanner
            }
            if model.isPaused { pausedBanner } else if chat.isPaused { botPausedBanner }
            messagesList
            // Commands first: they only appear for a leading "/", and when they do the mention list can't
            // be showing (a mention needs an "@" earlier in the draft).
            CommandPicker(draft: $chat.draft)
            MentionPicker(draft: $chat.draft, candidates: model.bots.filter { $0.id != chat.bot.id })
            ReplyStrip(quote: chat.replyingTo, bot: chat.replyingTo?.botID == nil ? nil : chat.bot) { chat.replyingTo = nil }
            PendingPicturesStrip(images: chat.pendingImages, folder: chat.imagesFolder) { chat.removePendingImage($0) }
            QueuedStrip(items: chat.queued) { chat.unqueue($0) }
            composer
        }
        .background(MeepleTheme.window)
        .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
            PictureInput.load(from: providers) { data in
                if let problem = chat.attachImage(data: data) { model.errorMessage = problem }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            BotAvatar(bot: chat.bot, size: 28, awake: chat.isStreaming)
            VStack(alignment: .leading, spacing: 2) {
                Text(chat.bot.name).font(.system(size: MeepleFont.body, weight: .semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    StatusDot(awake: chat.isStreaming)
                    // The bot's job text used to sit here. It's no longer editable anywhere, so a leftover
                    // value would read as a description the user couldn't change. Show live state instead.
                    Text(chat.isStreaming ? "Working…" : (chat.isPaused || model.isPaused ? "Paused" : "Ready"))
                }
                .font(.system(size: MeepleFont.caption))
                .foregroundStyle(MeepleTheme.muted)
            }
            Spacer()
        }
        .frame(height: MeepleMetrics.headerHeight)
        .modifier(ChatColumn())
    }

    private func banner<Trailing: View>(_ icon: String, _ text: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(MeepleTheme.muted)
                Text(text)
                Spacer()
                trailing()
            }
            .font(.system(size: MeepleFont.row))
            .modifier(ChatColumn(vertical: 8))
            .background(MeepleTheme.field)
            Hairline()
        }
    }

    private var apiKeyBanner: some View {
        banner("key", "Add an API key in Settings to start chatting.") {
            SettingsLink { Text("Open Settings") }.buttonStyle(MeepleButtonStyle())
        }
    }

    private var pausedBanner: some View {
        banner("pause", "Meeple is paused. Nothing streams and no tools run.") {
            Button("Resume All") { model.resumeAll() }.buttonStyle(MeepleButtonStyle())
        }
    }

    private var botPausedBanner: some View {
        banner("pause", chat.pauseReason ?? "\(chat.bot.name) is paused.") {
            Button("Resume \(chat.bot.name)") { model.resumeBot(chat.bot.id) }.buttonStyle(MeepleButtonStyle())
        }
    }

    /// "Forward to…" for one of this chat's messages: its words, pictures and files go to another chat or group.
    private func forwardAction(for message: ChatMessage) -> ForwardAction {
        let chat = chat, model = model
        return ForwardAction(targets: { model.forwardTargets(excluding: .bot(chat.bot.id)) }) { target in
            model.forwardFromUser(text: message.content.isEmpty ? (message.forwarded?.quote ?? "") : message.content, author: message.role == .user ? "You" : chat.bot.name,
                                  images: message.images, files: message.files, folder: chat.imagesFolder,
                                  fromName: "your chat with \(chat.bot.name)", to: target)
        }
    }

    /// A reply that only asked to message another bot has no text of its own to show.
    private static func rendersNothing(_ m: ChatMessage) -> Bool {
        guard m.role == .assistant, m.kind == .text, m.content.isEmpty, let calls = m.toolCalls, !calls.isEmpty else { return false }
        return calls.allSatisfy { $0.name == "message_bot" }
    }

    // MARK: Bot conversations collapse into one line

    enum ChatItem: Identifiable {
        case message(ChatMessage)
        case collapsed(CollapsedConversation)
        case tools(id: UUID, steps: [ToolStep], expandable: Bool)
        var id: UUID {
            switch self {
            case .message(let m): return m.id
            case .collapsed(let c): return c.id
            case .tools(let id, _, _): return id
            }
        }
        var lastMessage: ChatMessage? {
            if case .message(let m) = self { return m }
            return nil
        }
    }

    /// Back-and-forth with one bot (two or more hand-offs in a row, even across separate tasks) becomes one
    /// "N messages with A and B" line. The bot's own comments between the hand-offs fold into it; its last
    /// comment after the final hand-off stays visible. A single hand-off and its reply is left as it is.
    static func collapseConversations(_ messages: [ChatMessage]) -> [ChatItem] {
        var items: [ChatItem] = []
        var run: [ChatMessage] = []        // rows that belong to the conversation (including folded comments)
        var pending: [ChatMessage] = []    // the bot's comments since the last hand-off row
        var count = 0                       // bot-to-bot messages only
        var requests = 0
        var runOther: String?
        var lastTask: UUID?

        func flush() {
            if requests >= 2, let other = runOther, let task = lastTask, let first = run.first {
                items.append(.collapsed(CollapsedConversation(id: first.id, taskID: task, otherName: other,
                                                              count: count, date: first.date)))
            } else {
                items.append(contentsOf: run.map { .message($0) })
            }
            items.append(contentsOf: pending.map { .message($0) })
            run = []; pending = []; count = 0; requests = 0; runOther = nil; lastTask = nil
        }

        for m in messages {
            if m.hasAttachments || m.forwarded != nil {
                flush()   // never fold pictures or files out of sight
                items.append(.message(m))
                continue
            }
            if (m.kind == .notice && m.team != nil) || m.isFromBot, let team = m.team {
                if let other = runOther, other.caseInsensitiveCompare(team.otherBotName) != .orderedSame { flush() }
                run.append(contentsOf: pending); pending = []
                runOther = team.otherBotName; lastTask = team.taskID
                run.append(m); count += 1; requests += 1
            } else if !run.isEmpty, pending.isEmpty, m.role == .tool, m.toolName == "message_bot" {
                run.append(m); count += 1
            } else if !run.isEmpty, pending.isEmpty, run.last?.isFromBot == true, m.role == .assistant, m.kind == .text, !m.isError {
                run.append(m); count += 1   // this bot's own answer to the incoming message
            } else if !run.isEmpty, m.role == .assistant, m.kind == .text, !m.isError {
                pending.append(m)
            } else {
                flush()
                items.append(.message(m))
            }
        }
        flush()
        return items
    }

    /// Runs of tool calls, approvals and results become one group. An approval still waiting for you stays on its own.
    /// "Show tool calls" (Settings) decides how much of each run shows; approvals waiting for you always do.
    static func groupTools(_ items: [ChatItem], pending: Set<UUID>, display: ToolCallDisplay = .show) -> [ChatItem] {
        ToolRows.group(items, message: { $0.lastMessage }, pending: pending, display: display) { .tools(id: $0, steps: $1, expandable: $2) }
    }

    /// With tool rows hidden or collapsed, a bot busy with tools would otherwise look frozen.
    private var showsWorkingDots: Bool {
        guard chat.isStreaming, model.settings.toolCallDisplay != .show, chat.pendingApprovalIDs.isEmpty else { return false }
        guard let last = chat.messages.last else { return true }
        return !(last.role == .assistant && last.kind == .text && last.toolCalls == nil)   // that bubble shows its own dots
    }

    private var messagesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if chat.messages.isEmpty {
                        VStack(spacing: 10) {
                            BotAvatar(bot: chat.bot, size: 52, awake: chat.isStreaming)
                            Text("Say hello to \(chat.bot.name).").foregroundStyle(MeepleTheme.muted)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                    }
                    let visible = chat.messages.filter { !Self.rendersNothing($0) }
                    let items = Self.groupTools(Self.collapseConversations(visible), pending: Set(chat.pendingApprovalIDs),
                                                display: model.settings.toolCallDisplay)
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        switch item {
                        case .tools(_, let steps, let expandable):
                            ToolGroupRow(steps: steps, live: chat.isStreaming && index == items.count - 1, expandable: expandable)
                                .padding(.top, index == 0 ? 0 : 6)
                                .id(item.id)
                        case .collapsed(let convo):
                            CollapsedConversationRow(convo: convo, me: chat.bot, bots: model.bots)
                            .padding(.top, index == 0 ? 0 : 14)
                            .padding(.bottom, 6)
                            .id(item.id)
                        case .message(let message):
                            let prev = index > 0 ? items[index - 1].lastMessage : nil
                            let prevIsUser = prev.map { $0.role == .user && $0.kind == .text } ?? false
                            let isUser = message.role == .user && message.kind == .text
                            Group {
                                if message.kind == .approval {
                                    ApprovalCard(message: message, chat: chat)
                                } else if message.kind == .notice {
                                    NoticeRow(message: message,
                                              onContinue: chat.canContinue(message) ? { chat.continueAfterLimit() } : nil)
                                } else if message.isFromBot {
                                    BotMessageRow(sender: message.team?.otherBotName ?? "Another bot", text: message.content, expanded: botMessagesExpanded,
                                                  message: message, folder: chat.imagesFolder)
                                } else if message.role == .tool {
                                    ToolResultRow(message: message, expanded: botMessagesExpanded)
                                } else {
                                    MessageBubble(message: message, imagesFolder: chat.imagesFolder,
                                                  toolRanAlready: { if case .message(let n)? = items.indices.contains(index + 1) ? items[index + 1] : nil { return n.role == .tool || n.kind == .approval }; return false }(),
                                                  quotedBot: chat.bot, mentionNames: model.bots.map(\.name),
                                                  onReact: message.isError ? nil : { chat.react(to: message.id, with: $0) },
                                                  onReply: message.isError ? nil : { chat.startReply(to: message) },
                                                   forward: message.isError ? nil : forwardAction(for: message),
                                                   isStreaming: chat.isStreaming)
                                }
                            }
                            .padding(.top, index == 0 ? 0 : (prev == nil || prevIsUser == isUser ? 0 : 10))
                            .id(message.id)
                        }
                    }
                    if showsWorkingDots {
                        HStack(spacing: 8) {
                            ThinkingDots()
                                .padding(.horizontal, MeepleMetrics.bubbleH).padding(.vertical, MeepleMetrics.bubbleV)
                                .background(RoundedRectangle(cornerRadius: MeepleMetrics.bubbleRadius).fill(MeepleTheme.bubble))
                            Spacer()
                        }
                        .padding(.top, 8)
                        .help("\(chat.bot.name) is working")
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .modifier(ChatColumn(vertical: 20))
            }
            .onChange(of: chat.messages) { _, _ in
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            .background(
                Button("") { botMessagesExpanded.toggle() }
                    .keyboardShortcut("c", modifiers: .control)
                    .opacity(0).accessibilityHidden(true)
            )
        }
    }

    private var composer: some View {
        let empty = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && chat.pendingImages.isEmpty
        return HStack(alignment: .bottom, spacing: 8) {
            AttachMenu { data in
                if let problem = chat.attachImage(data: data) { model.errorMessage = problem }
            }
            Button { chat.draft += (chat.draft.isEmpty || chat.draft.hasSuffix(" ")) ? "@" : " @" } label: {
                Image(systemName: "at").font(.system(size: MeepleFont.field, weight: .medium)).foregroundStyle(MeepleTheme.muted)
                    .frame(width: 22, height: 26)
            }
            .buttonStyle(.plain)
            .help("Mention another bot so \(chat.bot.name) can bring them in")
            TextField("Message \(chat.bot.name)", text: $chat.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: MeepleFont.body))
                .lineLimit(1...6)
                .padding(.vertical, 4)
                .onSubmit {
                    // Return completes a half-typed command instead of sending it, so "/co" can't be sent
                    // by accident. The hint on the first row of the picker says this is what Return does.
                    if let completed = CommandQuery.autoComplete(chat.draft) {
                        chat.draft = completed
                    } else {
                        chat.send()
                    }
                }
                .disabled(chat.isPaused)
            if chat.isStreaming {
                if !empty {
                    Button { chat.send() } label: { roundIcon("arrow.up") }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(chat.isPaused)
                        .help("Send when the current reply finishes (Return)")
                }
                Button { chat.stop() } label: { roundIcon("stop.fill") }
                    .buttonStyle(.plain)
                    .help("Stop (queued messages go back in the box)")
            } else {
                Button { chat.send() } label: { roundIcon("arrow.up").opacity(empty || chat.isPaused ? 0.4 : 1) }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(chat.isPaused || empty)
                    .help("Send (Return)")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: MeepleMetrics.cardRadius).fill(MeepleTheme.field))
        .overlay(RoundedRectangle(cornerRadius: MeepleMetrics.cardRadius).strokeBorder(MeepleTheme.hairline))
        .modifier(ChatColumn(vertical: 0))
        .padding(.bottom, 16)
        .padding(.top, 4)
    }

    private func roundIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: MeepleFont.small, weight: .bold))
            .foregroundStyle(MeepleTheme.onAccent)
            .frame(width: 26, height: 26)
            .background(Circle().fill(MeepleTheme.accent))
    }
}

/// User messages are accent bubbles on the right; bot replies are bubbles on the left.
struct MessageBubble: View {
    let message: ChatMessage
    var imagesFolder: URL?
    /// A tool result follows, which already says what the tool did.
    var toolRanAlready = false
    var quotedBot: Bot?
    var mentionNames: [String] = []
    var onReact: ((String) -> Void)?
    var onReply: (() -> Void)?
    var forward: ForwardAction?
    /// Whether this chat is still working. An empty bubble only shows the waiting dots while it is:
    /// a reply that was stopped, or that failed before saying anything, must not look like it is
    /// still thinking.
    var isStreaming = false

    private var hasExtras: Bool { message.forwarded != nil || message.hasAttachments }

    /// Tool names when this message is only a tool call (no words), apart from `message_bot`, which has its own rows.
    private var toolOnlyNames: [String]? {
        guard message.role == .assistant, message.content.isEmpty, !message.isError,
              let calls = message.toolCalls?.filter({ $0.name != "message_bot" }), !calls.isEmpty else { return nil }
        return calls.map(\.name)
    }

    var body: some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 50)
                VStack(alignment: .trailing, spacing: 6) {
                    if let routine = message.scheduledName {
                        Label("Scheduled: \(routine)", systemImage: "clock.arrow.circlepath")
                            .font(.system(size: MeepleFont.caption, weight: .medium))
                            .foregroundStyle(MeepleTheme.muted)
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(Capsule().fill(MeepleTheme.pastel.opacity(0.22)))
                    }
                    MessageAttachments(forwarded: message.forwarded, images: message.images, files: message.files,
                                       folder: imagesFolder, alignment: .trailing)
                    if !message.content.isEmpty || !hasExtras {
                        if let quote = message.replyTo { ReplyQuoteBlock(quote: quote, bot: quote.botID == nil ? nil : quotedBot) }
                        MarkdownText(message.content.isEmpty ? "…" : message.content, color: MeepleTheme.onAccent,
                                     codeBackground: MeepleTheme.onAccent.opacity(0.12), mentions: mentionNames)
                        .padding(.horizontal, MeepleMetrics.bubbleH)
                        .padding(.vertical, MeepleMetrics.bubbleV)
                        .background(RoundedRectangle(cornerRadius: MeepleMetrics.bubbleRadius).fill(MeepleTheme.accent))
                    }
                    if let emoji = message.reaction { ReactionBadge(emoji: emoji) { onReact?(emoji) } }
                }
                .messageMenu(text: message.content, reaction: message.reaction, onReact: onReact, onReply: onReply, forward: forward)
                .frame(maxWidth: ChatLayout.bubbleMaxWidth, alignment: .trailing)
            }
        } else if toolOnlyNames != nil {
            if !toolRanAlready, let names = toolOnlyNames {
                Label("Using " + names.joined(separator: ", "), systemImage: "wrench.and.screwdriver")
                    .font(.system(size: MeepleFont.small))
                    .foregroundStyle(MeepleTheme.muted)
                    .padding(.leading, 4)
            }
        } else {
            HStack {
              VStack(alignment: .leading, spacing: 4) {
                if !message.content.isEmpty || (message.toolCalls == nil && !hasExtras) {
                VStack(alignment: .leading, spacing: 6) {
                    if !message.content.isEmpty || message.toolCalls == nil {
                        if message.content.isEmpty && !message.isError {
                            if isStreaming {
                                ThinkingDots()
                            } else {
                                Text("…").font(.system(size: MeepleFont.body)).foregroundStyle(MeepleTheme.muted)
                            }
                        } else {
                            if message.isError {
                                Text(message.content.isEmpty ? "…" : message.content)
                                    .font(.system(size: MeepleFont.body))
                                    .lineSpacing(2)
                                    .textSelection(.enabled)
                                    .foregroundStyle(MeepleTheme.danger)
                            } else {
                                MarkdownText(message.content.isEmpty ? "…" : message.content, color: MeepleTheme.text,
                                             codeBackground: MeepleTheme.text.opacity(0.08))
                            }
                        }
                    }
                }
                .padding(.horizontal, MeepleMetrics.bubbleH)
                .padding(.vertical, MeepleMetrics.bubbleV)
                .background(RoundedRectangle(cornerRadius: MeepleMetrics.bubbleRadius).fill(MeepleTheme.bubble))
                }
                MessageAttachments(forwarded: message.forwarded, images: message.images, files: message.files, folder: imagesFolder)
                if let emoji = message.reaction { ReactionBadge(emoji: emoji) { onReact?(emoji) } }
              }
              .messageMenu(text: message.content, reaction: message.reaction, onReact: onReact, onReply: onReply, forward: forward)
              .frame(maxWidth: ChatLayout.bubbleMaxWidth, alignment: .leading)
                Spacer(minLength: 50)
            }
        }
    }
}

/// A tool's result, shown small and quiet.
struct ToolResultRow: View {
    let message: ChatMessage
    var expanded = false

    /// For `message_bot`: the other bot's reply with the safety wrapper text removed.
    private var botReply: (name: String, body: String)? {
        guard message.toolName == "message_bot" else { return nil }
        let text = message.content
        guard let start = text.range(of: "\n---\n") else { return nil }
        var body = String(text[start.upperBound...])
        if let end = body.range(of: "\n</bot_message>") { body = String(body[..<end.lowerBound]) }
        var name = "Another bot"
        if text.hasPrefix("Reply from "), let paren = text.range(of: " (") {
            name = String(text[text.index(text.startIndex, offsetBy: 11)..<paren.lowerBound])
        }
        return (name, body.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        if let reply = botReply {
            BotMessageRow(sender: "\(reply.name) replied", text: reply.body, expanded: expanded)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: failed ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.system(size: MeepleFont.caption))
                Text(Self.summary(tool: message.toolName, result: message.content))
                    .lineLimit(expanded ? nil : 2)
                    .textSelection(.enabled)
            }
            .font(.system(size: MeepleFont.small))
            .foregroundStyle(MeepleTheme.muted)
            .padding(.leading, 4)
        }
    }

    private var failed: Bool {
        let c = message.content
        return c.hasPrefix("Not posted") || c.hasPrefix("Not run") || c.hasPrefix("Error")
    }

    static func summary(tool: String?, result: String) -> String { ToolSummary.line(tool: tool, result: result) }
}

/// A run of tool steps as one quiet line that opens to the individual steps.
struct ToolGroupRow: View {
    let steps: [ToolStep]
    let live: Bool
    /// Off for "Show tool calls: Collapsed": only the summary line, which doesn't open.
    var expandable = true
    @State private var open = false
    @State private var openStep: String?

    private var header: String {
        let names = steps.reduce(into: [String]()) { acc, s in
            let n = ToolSummary.friendly(s.toolName)
            if !acc.contains(n) { acc.append(n) }
        }
        let list = names.prefix(3).joined(separator: ", ") + (names.count > 3 ? "…" : "")
        if live, steps.contains(where: \.isRunning) { return "Working · \(steps.count) steps · \(list)" }
        return "Used \(steps.count) tools · \(list)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !expandable {
                HStack(spacing: 6) {
                    Image(systemName: steps.contains(where: \.failed) ? "exclamationmark.circle" : "wrench.and.screwdriver")
                        .font(.system(size: MeepleFont.caption))
                    Text(steps.count == 1 && !(live && steps[0].isRunning)
                         ? "Used 1 tool · \(ToolSummary.friendly(steps[0].toolName))" : header).lineLimit(1)
                    Spacer(minLength: 0)
                }
            } else if steps.count == 1, let only = steps.first {
                stepRow(only)
            } else {
                Button { open.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: steps.contains(where: \.failed) ? "exclamationmark.circle" : "wrench.and.screwdriver")
                            .font(.system(size: MeepleFont.caption))
                        Text(header).lineLimit(1)
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if open {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(steps) { stepRow($0) }
                    }
                    .padding(.leading, 17)
                }
            }
        }
        .font(.system(size: MeepleFont.small))
        .foregroundStyle(MeepleTheme.muted)
        .padding(.leading, 4)
    }

    private func stepRow(_ step: ToolStep) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { openStep = openStep == step.id ? nil : step.id } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: step.failed ? "exclamationmark.circle" : (step.isRunning ? "ellipsis.circle" : "checkmark.circle"))
                        .font(.system(size: MeepleFont.caption))
                    Text(step.line).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if openStep == step.id {
                Text(step.result ?? step.label)
                    .font(.system(size: MeepleFont.caption, design: .monospaced))
                    .lineLimit(30)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: MeepleMetrics.buttonRadius).fill(MeepleTheme.field))
            }
        }
    }
}

/// Asks the user before a risky tool runs. Only these buttons can approve; nothing the model or
/// a bot writes can.
struct ApprovalCard: View {
    let message: ChatMessage
    @ObservedObject var chat: ChatViewModel
    @State private var expanded = false

    private var info: ApprovalInfo? { message.approval }

    /// A short, plain description of what is being asked, taken from the tool's arguments.
    static func preview(_ info: ApprovalInfo?) -> String {
        guard let info else { return "" }
        let args = (try? JSONValue.parse(info.arguments)) ?? .object([:])
        switch info.toolName {
        case "run_command":
            return args["command"]?.stringValue ?? info.summary
        case "write_file":
            let n = args["text"]?.stringValue?.count ?? 0
            return "Write \(args["path"]?.stringValue ?? "a file") (\(n) characters)"
        case "write_note_file":
            let n = args["text"]?.stringValue?.count ?? 0
            return "Write note \(args["filename"]?.stringValue ?? "") (\(n) characters)"
        default:
            return info.summary.split(whereSeparator: \.isNewline).first.map(String.init) ?? info.toolName
        }
    }

    private var friendlyTool: String { (info?.toolName ?? "a tool").replacingOccurrences(of: "_", with: " ") }

    var body: some View {
        let pending = info?.status == .pending && chat.pendingApprovalIDs.contains(message.id)
        if pending {
            pendingCard
        } else {
            resolvedLine
        }
    }

    /// After an answer, just one quiet line. Click it to see everything.
    private var resolvedLine: some View {
        let status = info?.status
        let good = status == .approved
        return VStack(alignment: .leading, spacing: 6) {
            Button { expanded.toggle() } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: good ? "checkmark.shield" : "xmark.shield").font(.system(size: MeepleFont.caption))
                    Text("\(status?.label ?? "") · \(Self.preview(info))")
                        .lineLimit(expanded ? nil : 1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded, let info {
                Text(info.summary)
                    .font(.system(size: MeepleFont.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: MeepleMetrics.buttonRadius).fill(MeepleTheme.field))
            }
        }
        .font(.system(size: MeepleFont.small))
        .foregroundStyle(MeepleTheme.muted)
        .padding(.leading, 4)
    }

    private var pendingCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "lock")
                    .font(.system(size: MeepleFont.caption, weight: .semibold))
                    .foregroundStyle(MeepleTheme.pastel)
                Text("\(chat.bot.name) wants to use \(friendlyTool)")
                    .font(.system(size: MeepleFont.small, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Text(Self.preview(info))
                .font(.system(size: MeepleFont.small, design: .monospaced))
                .lineLimit(expanded ? 30 : 3)
                .textSelection(.enabled)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: MeepleMetrics.buttonRadius).fill(MeepleTheme.field))
            HStack(spacing: 6) {
                Button { expanded.toggle() } label: {
                    Text(expanded ? "Less" : "Details")
                        .frame(height: 24)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .font(.system(size: MeepleFont.caption))
                    .foregroundStyle(MeepleTheme.muted)
                Spacer()
                Button("Deny") { chat.deny(message.id) }
                    .buttonStyle(MeepleButtonStyle())
                Button("Always allow") { chat.approveAlways(message.id) }
                    .buttonStyle(MeepleButtonStyle())
                    .help("Approve this and stop asking for “\(info?.toolName ?? "this tool")”. You can turn it back on in Settings.")
                Button("Approve") { chat.approve(message.id) }
                    .buttonStyle(MeepleButtonStyle(primary: true))
            }
            if expanded, let info {
                Text(info.summary)
                    .font(.system(size: MeepleFont.caption))
                    .foregroundStyle(MeepleTheme.muted)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: 520, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: MeepleMetrics.cardRadius).fill(MeepleTheme.bubble.opacity(0.55)))
        .overlay(RoundedRectangle(cornerRadius: MeepleMetrics.cardRadius).strokeBorder(MeepleTheme.pastel.opacity(0.55)))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
    }
}

struct CollapsedConversation: Identifiable {
    let id: UUID
    let taskID: UUID
    let otherName: String
    let count: Int
    let date: Date
}

/// "7 messages with (A) and (B)", with the time above.
struct CollapsedConversationRow: View {
    let convo: CollapsedConversation
    let me: Bot
    let bots: [Bot]

    private var other: Bot? { bots.first { $0.name.caseInsensitiveCompare(convo.otherName) == .orderedSame } }

    private var timeLabel: String {
        let f = DateFormatter()
        let cal = Calendar.current
        f.dateFormat = "h:mm a"
        let time = f.string(from: convo.date)
        if cal.isDateInToday(convo.date) { return "Today \(time)" }
        if cal.isDateInYesterday(convo.date) { return "Yesterday \(time)" }
        f.dateFormat = "MMM d, h:mm a"
        return f.string(from: convo.date)
    }

    private func chip(_ name: String, _ bot: Bot?) -> some View {
        HStack(spacing: 6) {
            if let bot { BotAvatar(bot: bot, size: 20, awake: nil) }
            Text(name).foregroundStyle(MeepleTheme.text.opacity(0.9))
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            Text(timeLabel)
                .font(.system(size: MeepleFont.body))
                .foregroundStyle(MeepleTheme.muted)
            HStack(spacing: 6) {
                Text("\(convo.count) messages with")
                chip(me.name, me)
                Text("and")
                chip(convo.otherName, other)
            }
            .font(.system(size: 16))
            .foregroundStyle(MeepleTheme.muted)
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}

/// A small line for the user: a hand-off, a limit, a pause.
struct NoticeRow: View {
    let message: ChatMessage
    /// Set on the tool-limit notice at the end of a chat: shows a Continue button.
    var onContinue: (() -> Void)? = nil

    private var isLimitNotice: Bool { message.content.hasPrefix(ChatViewModel.toolLimitPrefix) }

    /// "Handed off to test: “Hi…”" splits into a title and a quoted preview.
    private var parts: (title: String, preview: String?) {
        let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = text.range(of: ": "), !isLimitNotice {
            let preview = String(text[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "“”\" ")).trimmingCharacters(in: .whitespaces)
            return (String(text[..<r.lowerBound]), preview.isEmpty ? nil : preview)
        }
        return (text, nil)
    }

    var body: some View {
        let (title, preview) = parts
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Label(title, systemImage: isLimitNotice ? "pause.circle" : "arrow.triangle.branch")
                    .font(.system(size: MeepleFont.small, weight: .semibold))
                    .foregroundStyle(MeepleTheme.text.opacity(0.75))
                if let preview {
                    Text(preview)
                        .font(.system(size: MeepleFont.small))
                        .foregroundStyle(MeepleTheme.text.opacity(0.65))
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .textSelection(.enabled)
                }
                if let onContinue {
                    Button("Continue", action: onContinue)
                        .controlSize(.small)
                        .padding(.top, 2)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: MeepleMetrics.cardRadius).fill(MeepleTheme.field))
            .overlay(RoundedRectangle(cornerRadius: MeepleMetrics.cardRadius).strokeBorder(MeepleTheme.hairline))
            .frame(maxWidth: ChatLayout.bubbleMaxWidth, alignment: .leading)
            Spacer(minLength: 50)
        }
    }
}

/// A message another bot sent through the router. Long ones are cut short until expanded with Ctrl+C.
struct BotMessageRow: View {
    let sender: String
    let text: String
    let expanded: Bool
    /// Pictures, files or a forward that came with it.
    var message: ChatMessage?
    var folder: URL?
    static let previewLimit = 400

    private var isLong: Bool { text.count > Self.previewLimit || text.filter { $0 == "\n" }.count > 6 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(sender, systemImage: "person.2")
                .font(.system(size: MeepleFont.caption, weight: .semibold))
                .foregroundStyle(MeepleTheme.muted)
            if !text.isEmpty {
                MarkdownText(text, color: MeepleTheme.text, codeBackground: MeepleTheme.text.opacity(0.08))
                    .frame(maxHeight: expanded || !isLong ? nil : 130, alignment: .top)
                    .clipped()
            }
            if let message {
                MessageAttachments(forwarded: message.forwarded, images: message.images, files: message.files, folder: folder)
            }
            if isLong && !expanded {
                Text("Shortened. Press Ctrl+C to show full bot messages.")
                    .font(.system(size: MeepleFont.caption)).foregroundStyle(MeepleTheme.muted)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: MeepleMetrics.cardRadius).strokeBorder(MeepleTheme.hairline, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }
}

/// One content width for the header, the messages and the message box, so they line up at any window size.
enum ChatLayout {
    /// Widest the column ever gets. Past this the window has given the pane more room than a chat needs,
    /// and the column is centred instead of stretching.
    static let columnWidth: CGFloat = 1100
    /// From the pane edge to the column. One number for the header, banners, strips and the message box —
    /// they used to disagree (18 in the header, 24 everywhere else) and the bot's face visibly overhung.
    static let gutter: CGFloat = 24
    /// Longest a bubble gets. A percentage of `columnWidth` meant ~130 characters a line on a big window;
    /// this is roughly 80, which is where prose stays readable.
    static let bubbleMaxWidth: CGFloat = 680
}

/// Puts a view in the chat column: capped at `columnWidth`, offset by `gutter`, centred in the pane.
struct ChatColumn: ViewModifier {
    var vertical: CGFloat?

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: ChatLayout.columnWidth, alignment: .leading)
            .padding(.horizontal, ChatLayout.gutter)
            .padding(.vertical, vertical ?? 0)
            .frame(maxWidth: .infinity, alignment: .center)
    }
}

/// Messages waiting for the current reply to finish, shown just above the message box.
struct QueuedStrip: View {
    let items: [QueuedMessage]
    let remove: (UUID) -> Void
    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items) { item in
                    HStack(spacing: 6) {
                        Text("Queued").font(.system(size: MeepleFont.caption, weight: .semibold)).foregroundStyle(MeepleTheme.muted)
                        Text(item.text.isEmpty ? "\(item.images.count) picture(s)" : item.text)
                            .font(.system(size: MeepleFont.small)).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        Button { remove(item.id) } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(MeepleTheme.muted)
                        }
                        .buttonStyle(.plain)
                        .help("Take back into the box")
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: MeepleMetrics.controlRadius).fill(MeepleTheme.field))
            .modifier(ChatColumn())
        }
    }
}
