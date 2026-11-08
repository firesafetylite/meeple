import SwiftUI
import AppKit
import MeepleCore
import MeepleUI

/// Catches only right-clicks (or Control-click) on top of a view; every other click goes to what's underneath.
struct RightClickCatcher: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.action = action
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) { view.action = action }

    final class CatcherView: NSView {
        var action: (() -> Void)?

        private func isMenuClick(_ e: NSEvent) -> Bool {
            e.type == .rightMouseDown || (e.type == .leftMouseDown && e.modifierFlags.contains(.control))
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let e = NSApp.currentEvent, isMenuClick(e) else { return nil }
            return super.hitTest(point)
        }

        override func rightMouseDown(with event: NSEvent) { action?() }
        override func mouseDown(with event: NSEvent) {
            if isMenuClick(event) { action?() } else { super.mouseDown(with: event) }
        }
    }
}

/// Right-click a message: a row of quick reactions, then Reply and Copy.
struct MessageMenuModifier: ViewModifier {
    let text: String
    let reaction: String?
    let onReact: ((String) -> Void)?
    let onReply: (() -> Void)?
    var forward: ForwardAction?
    @State private var open = false

    func body(content: Content) -> some View {
        content
            .overlay(RightClickCatcher { open = true })
            .popover(isPresented: $open, arrowEdge: .bottom) {
                MessageMenuContent(text: text, reaction: reaction, onReact: onReact, onReply: onReply, forward: forward) { open = false }
            }
    }
}

extension View {
    func messageMenu(text: String, reaction: String?, onReact: ((String) -> Void)?, onReply: (() -> Void)?,
                     forward: ForwardAction? = nil) -> some View {
        modifier(MessageMenuModifier(text: text, reaction: reaction, onReact: onReact, onReply: onReply, forward: forward))
    }
}

/// "Forward to…" in a message's menu: the chats it can go to, and what to do with the pick (returns a problem or nil).
struct ForwardAction {
    let targets: () -> [ForwardTarget.Option]
    let send: (ForwardTarget) -> String?
}

struct MessageMenuContent: View {
    let text: String
    let reaction: String?
    let onReact: ((String) -> Void)?
    let onReply: (() -> Void)?
    var forward: ForwardAction?
    let close: () -> Void
    @State private var showMore = false
    @State private var showForward = false
    @State private var forwardProblem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let onReact {
                HStack(spacing: 2) {
                    ForEach(Reactions.quick, id: \.self) { emoji in emojiButton(emoji, onReact) }
                    Button { withAnimation(.easeOut(duration: 0.15)) { showMore.toggle() } } label: {
                        Image(systemName: "face.smiling")
                            .font(.system(size: 17))
                            .foregroundStyle(MeepleTheme.muted)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("More reactions")
                }
                if showMore {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 2), count: 6), spacing: 2) {
                        ForEach(Reactions.more, id: \.self) { emoji in emojiButton(emoji, onReact) }
                    }
                    .padding(.top, 2)
                }
                Hairline().padding(.vertical, 8)
            }
            if let onReply {
                row("Reply", "arrowshape.turn.up.left") { onReply(); close() }
            }
            row("Copy", "doc.on.doc", disabled: text.isEmpty) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                close()
            }
            if let forward {
                row("Forward to…", "arrowshape.turn.up.right") {
                    withAnimation(.easeOut(duration: 0.15)) { showForward.toggle() }
                }
                if showForward {
                    let targets = forward.targets()
                    if targets.isEmpty {
                        Text("No other chats yet.").font(.system(size: MeepleFont.small)).foregroundStyle(MeepleTheme.muted).padding(.leading, 38).padding(.vertical, 4)
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(targets) { option in
                                row(option.name, option.isGroup ? "person.3" : "person.crop.circle") {
                                    if let problem = forward.send(option.target) { forwardProblem = problem } else { close() }
                                }
                                .padding(.leading, 16)
                            }
                        }
                    }
                    .frame(maxHeight: 220)
                    if let forwardProblem {
                        Text(forwardProblem).font(.system(size: MeepleFont.caption)).foregroundStyle(MeepleTheme.danger).padding(.leading, 6)
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 244)
        .background(MeepleTheme.field)
    }

    private func emojiButton(_ emoji: String, _ onReact: @escaping (String) -> Void) -> some View {
        Button { onReact(emoji); close() } label: {
            Text(emoji)
                .font(.system(size: 22))
                .frame(width: 36, height: 36)
                .background(Circle().fill(reaction == emoji ? MeepleTheme.selection : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("React with \(emoji)")
    }

    private func row(_ title: String, _ icon: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: MeepleFont.body)).frame(width: 22)
                Text(title).font(.system(size: MeepleFont.body, weight: .medium))
                Spacer()
            }
            .foregroundStyle(MeepleTheme.text)
            .padding(.horizontal, 6)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
    }
}

/// The reaction under a message; click it to take it back.
struct ReactionBadge: View {
    let emoji: String
    let remove: (() -> Void)?

    var body: some View {
        Button { remove?() } label: {
            Text(emoji)
                .font(.system(size: MeepleFont.field))
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Capsule().fill(MeepleTheme.field))
                .overlay(Capsule().strokeBorder(MeepleTheme.hairline))
        }
        .buttonStyle(.plain)
        .help("Remove reaction")
    }
}

/// The message being answered: a small faded outlined bubble above the reply, led by the bot's face and name in its color.
struct ReplyQuoteBlock: View {
    let quote: ReplyQuote
    var bot: Bot?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ReplyWho(quote: quote, bot: bot, size: 16, font: 12)
            Text(quote.text).font(.system(size: MeepleFont.small)).lineLimit(2).foregroundStyle(MeepleTheme.muted)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: MeepleMetrics.cardRadius).strokeBorder(MeepleTheme.hairline))
        .padding(.bottom, 1)
    }
}

/// A bot's face and name in its own color; "You" is plain text.
struct ReplyWho: View {
    let quote: ReplyQuote
    var bot: Bot?
    var size: CGFloat
    var font: CGFloat

    var body: some View {
        HStack(spacing: 6) {
            if let bot { BotAvatar(bot: bot, size: size, awake: nil) }
            Text(quote.name)
                .font(.system(size: font, weight: .semibold))
                .foregroundStyle(bot.map { Color(hex: BotPalette.tint(for: $0.colorHex)) } ?? MeepleTheme.muted)
                .lineLimit(1)
        }
    }
}

/// A quiet one-line "Replying to …" just above the message box, with a small button to drop it.
struct ReplyStrip: View {
    let quote: ReplyQuote?
    var bot: Bot?
    let cancel: () -> Void

    var body: some View {
        if let quote {
            HStack(spacing: 8) {
                Image(systemName: "arrowshape.turn.up.left").font(.system(size: MeepleFont.caption)).foregroundStyle(MeepleTheme.muted)
                ReplyWho(quote: quote, bot: bot, size: 16, font: 12)
                Text(quote.text).font(.system(size: MeepleFont.small)).foregroundStyle(MeepleTheme.muted).lineLimit(1)
                Spacer(minLength: 8)
                Button(action: cancel) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(MeepleTheme.muted)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Cancel reply")
            }
            .modifier(ChatColumn())
            .padding(.top, 8)
        }
    }
}
