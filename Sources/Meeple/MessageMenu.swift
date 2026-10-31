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
    @State private var open = false

    func body(content: Content) -> some View {
        content
            .overlay(RightClickCatcher { open = true })
            .popover(isPresented: $open, arrowEdge: .bottom) {
                MessageMenuContent(text: text, reaction: reaction, onReact: onReact, onReply: onReply) { open = false }
            }
    }
}

extension View {
    func messageMenu(text: String, reaction: String?, onReact: ((String) -> Void)?, onReply: (() -> Void)?) -> some View {
        modifier(MessageMenuModifier(text: text, reaction: reaction, onReact: onReact, onReply: onReply))
    }
}

struct MessageMenuContent: View {
    let text: String
    let reaction: String?
    let onReact: ((String) -> Void)?
    let onReply: (() -> Void)?
    let close: () -> Void
    @State private var showMore = false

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
                Image(systemName: icon).font(.system(size: 14)).frame(width: 22)
                Text(title).font(.system(size: 14, weight: .medium))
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
                .font(.system(size: 13))
                .padding(.horizontal, 7)
                .frame(height: 22)
                .background(Capsule().fill(MeepleTheme.field))
                .overlay(Capsule().strokeBorder(MeepleTheme.hairline))
        }
        .buttonStyle(.plain)
        .help("Remove reaction")
    }
}

/// The quote at the top of a reply bubble.
struct ReplyQuoteBlock: View {
    let quote: ReplyQuote
    let color: Color

    var body: some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 1.5).fill(color.opacity(0.55)).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(quote.name).font(.system(size: 11.5, weight: .semibold))
                Text(quote.text).font(.system(size: 12)).lineLimit(2)
            }
            .foregroundStyle(color.opacity(0.8))
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// "Replying to …" above the message box, with a button to drop it.
struct ReplyStrip: View {
    let quote: ReplyQuote?
    let cancel: () -> Void

    var body: some View {
        if let quote {
            HStack(spacing: 8) {
                Image(systemName: "arrowshape.turn.up.left").font(.system(size: 12)).foregroundStyle(MeepleTheme.muted)
                RoundedRectangle(cornerRadius: 1.5).fill(MeepleTheme.pastel).frame(width: 3, height: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Replying to \(quote.name)").font(.system(size: 11.5, weight: .semibold))
                    Text(quote.text).font(.system(size: 12)).lineLimit(1).foregroundStyle(MeepleTheme.muted)
                }
                Spacer()
                Button(action: cancel) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 15)).foregroundStyle(MeepleTheme.muted)
                }
                .buttonStyle(.plain)
                .help("Cancel reply")
            }
            .frame(maxWidth: ChatLayout.columnWidth)
            .padding(.horizontal, 24)
            .padding(.top, 6)
            .frame(maxWidth: .infinity)
        }
    }
}
