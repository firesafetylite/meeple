import SwiftUI
import MeepleCore
import MeepleUI

/// Bots ▸ Activity Log…: tool runs, approval answers and bot-to-bot messages, newest first.
struct ActivityLogView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var log: ActivityLog
    @State private var botFilter: UUID?
    @State private var confirmingClear = false

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .medium
        f.doesRelativeDateFormatting = true
        return f
    }()

    var body: some View {
        let shown = log.newestFirst(bot: botFilter)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Activity Log").font(.system(size: MeepleFont.body, weight: .semibold))
                Spacer()
                Picker("Bot", selection: $botFilter) {
                    Text("All bots").tag(UUID?.none)
                    ForEach(model.bots) { bot in Text(bot.name).tag(UUID?.some(bot.id)) }
                }
                .labelsHidden()
                .frame(width: 150)
                Button("Clear log") { confirmingClear = true }
                    .buttonStyle(MeepleQuietButtonStyle())
                    .disabled(log.entries.isEmpty)
            }
            .padding(.horizontal, MeepleMetrics.listGutter)
            .frame(height: MeepleMetrics.headerHeight)
            Hairline()
            if shown.isEmpty {
                Text(log.entries.isEmpty ? "Nothing yet. Tool runs, approvals and messages between bots show up here."
                                         : "Nothing for this bot yet.")
                    .foregroundStyle(MeepleTheme.muted)
                    .multilineTextAlignment(.center)
                    .padding(40)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(shown) { entry in
                            row(entry)
                            Hairline()
                        }
                    }
                    .padding(.horizontal, MeepleMetrics.listGutter)
                    .padding(.vertical, 6)
                }
            }
        }
        .frame(minWidth: 520, minHeight: 360)
        .background(MeepleTheme.window)
        .foregroundStyle(MeepleTheme.text)
        .confirmationDialog("Clear the activity log?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear Log", role: .destructive) { log.clear() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes every entry from the log. Chats and memory are not touched.")
        }
    }

    private func row(_ e: ActivityEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon(e)).font(.system(size: MeepleFont.caption)).foregroundStyle(MeepleTheme.muted).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title(e)).font(.system(size: MeepleFont.small, weight: .medium)).lineLimit(1)
                    Text(e.result)
                        .font(.system(size: MeepleFont.caption, weight: .medium))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(highlight(e) ? MeepleTheme.pastel.opacity(0.35) : MeepleTheme.field))
                }
                if !e.summary.isEmpty {
                    Text(e.summary).font(.system(size: MeepleFont.small, design: e.kind == .message ? .default : .monospaced))
                        .foregroundStyle(MeepleTheme.muted).lineLimit(3).textSelection(.enabled)
                }
                if let d = e.detail, !d.isEmpty {
                    Text(d).font(.system(size: MeepleFont.caption)).foregroundStyle(MeepleTheme.muted).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Text(Self.time.string(from: e.date)).font(.system(size: MeepleFont.caption)).foregroundStyle(MeepleTheme.muted).monospacedDigit()
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
    }

    private func title(_ e: ActivityEntry) -> String {
        switch e.kind {
        case .tool: return "\(e.botName) · \(e.toolName ?? "tool")"
        case .approval: return "\(e.botName) · \(e.toolName ?? "tool") approval"
        case .message: return "\(e.botName) → \(e.toName ?? "?")"
        case .routine: return "\(e.botName) · routine"
        case .request: return "\(e.botName) · request"
        }
    }

    private func icon(_ e: ActivityEntry) -> String {
        switch e.kind {
        case .tool: return "wrench.and.screwdriver"
        case .approval: return "checkmark.shield"
        case .message: return "arrow.left.arrow.right"
        case .routine: return "clock.arrow.circlepath"
        case .request: return "chart.bar.doc.horizontal"
        }
    }

    /// Lavender for the results worth a second look.
    private func highlight(_ e: ActivityEntry) -> Bool {
        ["failed", "denied", "timed out", "blocked", "skipped"].contains(e.result)
    }
}

/// Opens the Activity Log window (menus can't read `openWindow` directly).
struct ActivityLogMenuItem: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Activity Log…") { openWindow(id: "activity") }
            .keyboardShortcut("l", modifiers: [.command, .shift])
    }
}
