import SwiftUI
import MeepleCore
import MeepleUI

/// A group chat: you and several bots in one conversation.
struct GroupChatView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var ui: UIState
    @ObservedObject var chat: GroupChatViewModel

    private func bot(_ id: UUID?) -> Bot? { id.flatMap { model.bot($0) } }

    /// "Forward to…" for one of this group's messages: its words, pictures and files go to a bot's chat or another group.
    private func forwardAction(for message: GroupMessage) -> ForwardAction {
        let chat = chat, model = model
        return ForwardAction(targets: { model.forwardTargets(excluding: .group(chat.group.id)) }) { target in
            model.forwardFromUser(text: message.text.isEmpty ? (message.forwarded?.quote ?? "") : message.text, author: message.senderName, images: message.images, files: message.files,
                                  folder: chat.imagesFolder, fromName: chat.group.name, to: target)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            if model.isPaused {
                HStack(spacing: 8) {
                    Image(systemName: "pause").foregroundStyle(MeepleTheme.muted)
                    Text("Meeple is paused. Nobody replies until you resume.")
                    Spacer()
                    Button("Resume All") { model.resumeAll() }.buttonStyle(MeepleButtonStyle())
                }
                .font(.system(size: MeepleFont.small))
                .padding(.horizontal, 18).padding(.vertical, 8)
                .background(MeepleTheme.field)
                Hairline()
            }
            messagesList
            MentionPicker(draft: $chat.draft, candidates: chat.members)
            ReplyStrip(quote: chat.replyingTo, bot: bot(chat.replyingTo?.botID)) { chat.replyingTo = nil }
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
            HStack(spacing: 6) {
                ForEach(chat.members.prefix(4)) { member in
                    BotAvatar(bot: member, size: 26, awake: chat.typing.contains(member.id))
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(chat.group.name).font(.system(size: MeepleFont.body, weight: .semibold)).lineLimit(1)
                Text(chat.members.map(\.name).joined(separator: ", "))
                    .font(.system(size: MeepleFont.caption))
                    .foregroundStyle(MeepleTheme.muted)
                    .lineLimit(1)
            }
            Spacer()
            Button { ui.groupEditor = .edit(chat.group.id) } label: { Label("Edit Group", systemImage: "pencil") }
                .buttonStyle(MeepleQuietButtonStyle())
                .help("Rename the group or change who is in it")
        }
        .frame(height: MeepleMetrics.headerHeight)
        .modifier(ChatColumn())
    }

    private var messagesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if chat.messages.isEmpty {
                        VStack(spacing: 6) {
                            Text("Say something to the group").font(.system(size: MeepleFont.body, weight: .semibold))
                            Text("Name a bot to talk to just that one, or say \"everyone\" to hear from all.")
                                .multilineTextAlignment(.center)
                                .foregroundStyle(MeepleTheme.muted)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                    }
                    ForEach(Array(chat.messages.enumerated()), id: \.element.id) { index, message in
                        let prev = index > 0 ? chat.messages[index - 1] : nil
                        let sameSender = prev?.senderBotID == message.senderBotID && prev?.isError == message.isError
                        GroupMessageRow(message: message, bot: bot(message.senderBotID), showSender: !sameSender, imagesFolder: chat.imagesFolder,
                                        isTyping: chat.liveMessageIDs.contains(message.id),
                                        quotedBot: bot(message.replyTo?.botID),
                                        mentionNames: model.bots.map(\.name),
                                        onReact: message.isError ? nil : { chat.react(to: message.id, with: $0) },
                                        onReply: message.isError ? nil : { chat.startReply(to: message) },
                                        forward: message.isError ? nil : forwardAction(for: message))
                            .padding(.top, index == 0 ? 0 : (sameSender ? 3 : 12))
                            .id(message.id)
                    }
                    ForEach(chat.typing.filter { id in !chat.messages.contains { $0.senderBotID == id && chat.liveMessageIDs.contains($0.id) } }, id: \.self) { id in
                        if let b = bot(id) {
                            HStack(spacing: 8) {
                                BotAvatar(bot: b, size: 24, awake: true)
                                ThinkingDots()
                                    .padding(.horizontal, MeepleMetrics.bubbleH).padding(.vertical, MeepleMetrics.bubbleV)
                                    .background(RoundedRectangle(cornerRadius: MeepleMetrics.bubbleRadius).fill(MeepleTheme.bubble))
                                Spacer()
                            }
                            .padding(.top, 12)
                        }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .modifier(ChatColumn(vertical: 20))
            }
            .onChange(of: chat.messages) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: chat.typing) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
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
            .help("Mention a bot: only the bots you @ will answer")
            TextField("Message \(chat.group.name)  (@ to pick bots)", text: $chat.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: MeepleFont.body))
                .lineLimit(1...6)
                .padding(.vertical, 4)
                .onSubmit { chat.sendDraft() }
                .disabled(model.isPaused)
            if chat.isRunning {
                if !empty {
                    Button { chat.sendDraft() } label: { roundIcon("arrow.up") }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(model.isPaused)
                        .help("Send when the current reply finishes (Return)")
                }
                Button { chat.stop() } label: { roundIcon("stop.fill") }
                    .buttonStyle(.plain)
                    .help("Stop (queued messages go back in the box)")
            } else {
                Button { chat.sendDraft() } label: { roundIcon("arrow.up").opacity(empty || model.isPaused ? 0.4 : 1) }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(model.isPaused || empty)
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

/// You on the right in an accent bubble; each bot on the left with its face and name.
struct GroupMessageRow: View {
    let message: GroupMessage
    let bot: Bot?
    let showSender: Bool
    var imagesFolder: URL?
    var isTyping = false
    var quotedBot: Bot?
    var mentionNames: [String] = []
    var onReact: ((String) -> Void)?
    var onReply: (() -> Void)?
    var forward: ForwardAction?

    var body: some View {
        if message.isUser && !message.isError {
            HStack {
                Spacer(minLength: 50)
                VStack(alignment: .trailing, spacing: 6) {
                    MessageAttachments(forwarded: message.forwarded, images: message.images, files: message.files,
                                       folder: imagesFolder, alignment: .trailing)
                    if !message.text.isEmpty {
                        if let quote = message.replyTo { ReplyQuoteBlock(quote: quote, bot: quotedBot) }
                        MarkdownText(message.text, color: MeepleTheme.onAccent, codeBackground: MeepleTheme.onAccent.opacity(0.12), mentions: mentionNames)
                        .padding(.horizontal, MeepleMetrics.bubbleH).padding(.vertical, MeepleMetrics.bubbleV)
                        .background(RoundedRectangle(cornerRadius: MeepleMetrics.bubbleRadius).fill(MeepleTheme.accent))
                    }
                    if let emoji = message.reaction { ReactionBadge(emoji: emoji) { onReact?(emoji) } }
                }
                .messageMenu(text: message.text, reaction: message.reaction, onReact: onReact, onReply: onReply, forward: forward)
                .frame(maxWidth: ChatLayout.bubbleMaxWidth, alignment: .trailing)
            }
        } else if message.isUser {
            Text(message.text)
                .font(.system(size: MeepleFont.small))
                .foregroundStyle(MeepleTheme.danger)
                .frame(maxWidth: .infinity)
        } else {
            HStack(alignment: .top, spacing: 8) {
                if showSender, let bot {
                    BotAvatar(bot: bot, size: 24, awake: isTyping ? true : nil)
                } else {
                    Color.clear.frame(width: 24, height: 24)
                }
                VStack(alignment: .leading, spacing: 4) {
                    if showSender {
                        Text(message.senderName)
                            .font(.system(size: MeepleFont.caption, weight: .semibold))
                            .foregroundStyle(MeepleTheme.muted)
                            .padding(.leading, 4)
                    }
                    let colors = bot.map { BotAvatar.bubble(for: $0.colorHex) }
                    let ink = message.isError ? MeepleTheme.danger : (colors?.ink ?? MeepleTheme.text)
                    if !message.text.isEmpty || message.isError || (message.forwarded == nil && !message.hasAttachments) {
                    Group {
                        if message.isError {
                            Text(message.text).font(.system(size: MeepleFont.body)).foregroundStyle(MeepleTheme.danger)
                        } else {
                            MarkdownText(message.text, color: ink, codeBackground: ink.opacity(0.10), mentions: mentionNames)
                        }
                    }
                    .padding(.horizontal, MeepleMetrics.bubbleH).padding(.vertical, MeepleMetrics.bubbleV)
                    .background(RoundedRectangle(cornerRadius: MeepleMetrics.bubbleRadius).fill(message.isError ? MeepleTheme.bubble : (colors?.fill ?? MeepleTheme.bubble)))
                    }
                    MessageAttachments(forwarded: message.forwarded, images: message.images, files: message.files, folder: imagesFolder)
                    if let emoji = message.reaction { ReactionBadge(emoji: emoji) { onReact?(emoji) } }
                }
                .messageMenu(text: message.text, reaction: message.reaction, onReact: onReact, onReply: onReply, forward: forward)
                .frame(maxWidth: ChatLayout.bubbleMaxWidth, alignment: .leading)
                Spacer(minLength: 50)
            }
        }
    }
}

/// New Group Chat / Edit Group sheet: a name and the bots in it.
struct GroupEditorSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let editor: UIState.GroupEditor

    @State private var name = ""
    @State private var picked: Set<UUID> = []
    @State private var replyMode: GroupReplyMode = .relevant
    @State private var replyStyle: GroupReplyStyle = .thinkThenTalk
    @State private var error: String?
    @State private var confirmingDelete = false

    private var editingID: UUID? {
        if case .edit(let id) = editor { return id }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(editingID == nil ? "New Group Chat" : "Edit Group").font(.system(size: MeepleFont.title, weight: .semibold))
            VStack(alignment: .leading, spacing: 4) {
                Text("Name").font(.system(size: MeepleFont.caption, weight: .medium)).foregroundStyle(MeepleTheme.muted)
                TextField("Planning crew", text: $name)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: MeepleMetrics.controlRadius).fill(MeepleTheme.field))
                    .overlay(RoundedRectangle(cornerRadius: MeepleMetrics.controlRadius).strokeBorder(MeepleTheme.hairline))
            }
            Text("Bots in the group (pick at least two)").font(.system(size: MeepleFont.caption, weight: .medium)).foregroundStyle(MeepleTheme.muted)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(model.bots) { bot in
                        Button {
                            if picked.contains(bot.id) { picked.remove(bot.id) }
                            else if picked.count < AppModel.maxGroupMembers { picked.insert(bot.id) }
                        } label: {
                            HStack(spacing: 10) {
                                BotAvatar(bot: bot, size: 28, awake: nil)
                                Text(bot.name).font(.system(size: MeepleFont.body))
                                Spacer()
                                Image(systemName: picked.contains(bot.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(picked.contains(bot.id) ? MeepleTheme.pastel : MeepleTheme.muted)
                            }
                            .padding(.horizontal, 8).frame(height: 40)
                            .background(RoundedRectangle(cornerRadius: MeepleMetrics.controlRadius).fill(picked.contains(bot.id) ? MeepleTheme.selection : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(minHeight: 120, maxHeight: 300)
            VStack(alignment: .leading, spacing: 4) {
                Text("Bots reply").font(.system(size: MeepleFont.caption, weight: .medium)).foregroundStyle(MeepleTheme.muted)
                Picker("Bots reply", selection: $replyMode) {
                    Text("Only when relevant").tag(GroupReplyMode.relevant)
                    Text("Every bot").tag(GroupReplyMode.everyone)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(!model.settings.smartGroupReplies)
                Text(!model.settings.smartGroupReplies
                     ? "Smart group replies is off in Settings, so every bot answers each message."
                     : replyMode == .relevant
                     ? "The bot you name, or the one the message is for, answers. Say \"everyone\" to hear from all."
                     : "Every bot answers each message.")
                    .font(.system(size: MeepleFont.caption)).foregroundStyle(MeepleTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Reply style").font(.system(size: MeepleFont.small)).padding(.top, 4)
                Picker("Reply style", selection: $replyStyle) {
                    Text("Think first, then take turns").tag(GroupReplyStyle.thinkThenTalk)
                    Text("All at once").tag(GroupReplyStyle.allAtOnce)
                }
                .labelsHidden()
                .controlSize(.small)
                Text(replyStyle == .thinkThenTalk && !model.settings.thinkBeforeReplying
                     ? "\"Think before replying\" is off in Settings, so bots skip planning and just take turns, building on earlier replies or staying quiet."
                     : replyStyle == .thinkThenTalk
                     ? "When several bots could answer, each plans quietly first. Then the ones with something to add speak one at a time, building on earlier replies or staying quiet."
                     : "When several bots answer, they all write at once, each with its own take.")
                    .font(.system(size: MeepleFont.caption)).foregroundStyle(MeepleTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.bots.count < 2 {
                Text("Make at least two bots first.").foregroundStyle(MeepleTheme.muted).font(.callout)
            }
            if let error {
                Text(error).foregroundStyle(MeepleTheme.danger).font(.callout)
            }
            HStack(spacing: 6) {
                if let id = editingID {
                    Button("Delete Group…") { confirmingDelete = true }
                        .buttonStyle(.plain).foregroundStyle(MeepleTheme.danger)
                        .confirmationDialog("Delete this group chat?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                            Button("Delete Group and its Messages", role: .destructive) { model.deleteGroup(id: id); dismiss() }
                            Button("Cancel", role: .cancel) {}
                        } message: { Text("The bots stay. Only this group's messages are removed.") }
                }
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(MeepleButtonStyle()).keyboardShortcut(.cancelAction)
                Button(editingID == nil ? "Create" : "Save", action: save)
                    .buttonStyle(MeepleButtonStyle(primary: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || picked.count < 2)
            }
        }
        .padding(MeepleMetrics.sheetInsets)
        .frame(width: MeepleMetrics.sheetWidth)
        .background(MeepleTheme.window)
        .onAppear {
            if let id = editingID, let g = model.groups.first(where: { $0.id == id }) {
                name = g.name
                picked = Set(g.memberIDs)
                replyMode = g.replyMode
                replyStyle = g.replyStyle
            }
        }
    }

    private func save() {
        let ordered = model.bots.map(\.id).filter(picked.contains)
        do {
            if let id = editingID { try model.updateGroup(id: id, name: name, memberIDs: ordered, replyMode: replyMode, replyStyle: replyStyle) }
            else {
                try model.createGroup(name: name, memberIDs: ordered, replyMode: replyMode, replyStyle: replyStyle)
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
