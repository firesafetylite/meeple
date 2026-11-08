import SwiftUI
import MeepleCore
import MeepleUI

/// Bots ▸ Search… (⇧⌘F): finds text in every bot chat and group chat, plus bot names.
struct SearchView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var query = ""
    @State private var sections: [ChatSearch.Section] = []
    @FocusState private var focused: Bool

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(MeepleTheme.muted)
                TextField("Search all chats and bot names", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: MeepleFont.body))
                    .focused($focused)
                    .onSubmit { if let first = sections.first { open(first.target) } }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").frame(width: 24, height: 24).contentShape(Rectangle())
                    }
                        .buttonStyle(.plain).foregroundStyle(MeepleTheme.muted)
                }
            }
            .padding(.horizontal, MeepleMetrics.listGutter)
            .frame(height: 48)
            Hairline()
            content
        }
        .frame(minWidth: 520, minHeight: 360)
        .background(MeepleTheme.window)
        .foregroundStyle(MeepleTheme.text)
        .onAppear { focused = true; refresh() }
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            refresh()
        }
    }

    @ViewBuilder private var content: some View {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            note("Type to search messages in every chat and group chat.")
        } else if sections.isEmpty {
            note("No results for \u{201C}\(trimmed)\u{201D}.")
        } else {
            let count = sections.reduce(0) { $0 + $1.hits.count }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.hits) { hit in
                                row(hit, section: section)
                            }
                        } header: {
                            header(section)
                        }
                    }
                    if count >= ChatSearch.defaultLimit {
                        Text("Showing the newest \(ChatSearch.defaultLimit) results. Add words to narrow it down.")
                            .font(.system(size: MeepleFont.caption)).foregroundStyle(MeepleTheme.muted)
                            .padding(14)
                    }
                }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(MeepleTheme.muted)
            .multilineTextAlignment(.center)
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func header(_ s: ChatSearch.Section) -> some View {
        HStack(spacing: 6) {
            Image(systemName: s.isGroup ? "person.3" : "person").font(.system(size: MeepleFont.caption))
            Text(s.title).font(.system(size: MeepleFont.caption, weight: .semibold))
            Text("\(s.hits.count)").font(.system(size: MeepleFont.caption, weight: .medium))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill(MeepleTheme.pastel.opacity(0.3)))
            Spacer()
        }
        .foregroundStyle(MeepleTheme.muted)
        .padding(.horizontal, MeepleMetrics.listGutter)
        .padding(.vertical, 6)
        .background(MeepleTheme.sidebar)
    }

    private func row(_ hit: ChatSearch.Hit, section: ChatSearch.Section) -> some View {
        Button { open(section.target) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(hit.speaker).font(.system(size: MeepleFont.caption, weight: .medium)).foregroundStyle(MeepleTheme.muted)
                    Text(highlighted(hit.snippet)).font(.system(size: MeepleFont.small)).lineLimit(2)
                }
                Spacer(minLength: 8)
                Text(Self.time.string(from: hit.date)).font(.system(size: MeepleFont.caption)).foregroundStyle(MeepleTheme.muted).monospacedDigit()
            }
            .padding(.horizontal, MeepleMetrics.listGutter)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(SearchRowStyle())
    }

    private func highlighted(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let r = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]),
              let lower = AttributedString.Index(r.lowerBound, within: out),
              let upper = AttributedString.Index(r.upperBound, within: out) else { return out }
        out[lower..<upper].font = .system(size: MeepleFont.small, weight: .semibold)
        out[lower..<upper].backgroundColor = MeepleTheme.pastel.opacity(0.35)
        return out
    }

    private func refresh() { sections = model.search(query) }

    private func open(_ target: ChatSearch.Target) {
        model.open(target)
        openWindow(id: "main")
        dismissWindow(id: "search")
    }
}

private struct SearchRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(configuration.isPressed ? MeepleTheme.selection : Color.clear)
    }
}

/// Opens the Search window (menus can't read `openWindow` directly).
struct SearchMenuItem: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Search…") { openWindow(id: "search") }
            .keyboardShortcut("f", modifiers: [.command, .shift])
    }
}
