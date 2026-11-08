import SwiftUI
import MeepleCore

/// A bot's memory: budget meter, add field, searchable note cards (newest first).
public struct MemoryPane: View {
    let bot: Bot
    @ObservedObject var memory: BotMemory
    @State private var draft = ""
    @State private var query = ""
    @State private var error: String?
    @State private var editingID: UUID?
    @State private var editText = ""
    @FocusState private var addFocused: Bool

    public init(bot: Bot, memory: BotMemory) {
        self.bot = bot
        self.memory = memory
    }

    private var tint: Color { MeepleTheme.pastel }
    private var budget: MemoryBrowser.Budget { MemoryBrowser.budget(memory.notes) }
    private var visible: [MemoryNote] { MemoryBrowser.visible(memory.notes, query: query) }

    static let example = "I prefer short answers with bullet points."

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            meter
            addRow
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(MeepleTheme.danger)
                    .transition(.opacity)
            }
            if memory.notes.isEmpty {
                emptyState
            } else {
                if memory.notes.count >= MemoryBrowser.searchThreshold {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(MeepleTheme.muted)
                        TextField("Search \(memory.notes.count) notes", text: $query)
                            .textFieldStyle(.plain)
                        if !query.isEmpty {
                            Button { query = "" } label: {
                                Image(systemName: "xmark.circle.fill").frame(width: 20, height: 20).contentShape(Rectangle())
                            }
                                .buttonStyle(.plain).foregroundStyle(MeepleTheme.muted)
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: MeepleMetrics.buttonRadius).fill(MeepleTheme.field))
                }
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(visible) { note in
                            NoteCard(note: note, bot: bot, tint: tint,
                                     isEditing: editingID == note.id, editText: $editText,
                                     onEdit: { beginEdit(note) }, onSave: { saveEdit(note) },
                                     onCancel: { withAnimation(.snappy) { editingID = nil } },
                                     onDelete: { delete(note) })
                                .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
                        }
                        if visible.isEmpty {
                            Text("No notes match “\(query)”.").foregroundStyle(MeepleTheme.muted).padding(.top, 20)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .animation(.snappy(duration: 0.25), value: memory.notes)
        .animation(.snappy(duration: 0.2), value: error)
    }

    private var meter: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(memory.notes.count) \(memory.notes.count == 1 ? "note" : "notes")").font(.system(size: MeepleFont.field, weight: .semibold))
                Spacer()
                Text("\(budget.used.formatted()) / \(budget.limit.formatted())")
                    .font(.caption).foregroundStyle(MeepleTheme.muted).monospacedDigit()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(MeepleTheme.selection)
                    Capsule().fill(budget.fraction > 0.85 ? MeepleTheme.danger : tint)
                        .frame(width: max(budget.used > 0 ? 6 : 0, geo.size.width * budget.fraction))
                }
            }
            .frame(height: 4)
            .animation(.snappy, value: budget.used)
            Text(budget.isFull
                 ? "\(budget.leftOut) older \(budget.leftOut == 1 ? "note doesn't" : "notes don't") fit and \(budget.leftOut == 1 ? "is" : "are") left out of the prompt."
                 : "Added to \(bot.name)'s instructions in every chat.")
                .font(.caption).foregroundStyle(budget.isFull ? MeepleTheme.danger : MeepleTheme.muted)
        }
    }

    private var addRow: some View {
        HStack(spacing: 8) {
            TextField("", text: $draft, prompt: Text("Add something for \(bot.name) to remember…"))
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: MeepleMetrics.buttonRadius).fill(MeepleTheme.field))
                .overlay(RoundedRectangle(cornerRadius: MeepleMetrics.buttonRadius).strokeBorder(MeepleTheme.hairline))
                .focused($addFocused)
                .onSubmit(add)
            Button("Add", action: add)
                .buttonStyle(MeepleButtonStyle(primary: true))
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            BotAvatar(bot: bot, size: 44)
            Text("Nothing remembered yet").font(.system(size: MeepleFont.body, weight: .semibold))
            Text("Notes you add here, or that \(bot.name) saves, shape every chat.")
                .font(.system(size: MeepleFont.small)).foregroundStyle(MeepleTheme.muted).multilineTextAlignment(.center)
            Button {
                draft = Self.example
                addFocused = true
            } label: {
                Text("Try: “\(Self.example)”").font(.system(size: MeepleFont.small)).foregroundStyle(MeepleTheme.muted)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule().fill(MeepleTheme.selection))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    private func add() {
        run { try memory.add(draft, source: .user); draft = "" }
    }

    private func beginEdit(_ note: MemoryNote) {
        editText = note.text
        withAnimation(.snappy) { editingID = note.id }
    }

    private func saveEdit(_ note: MemoryNote) {
        run {
            if editText != note.text { try memory.update(id: note.id, text: editText) }
            editingID = nil
        }
    }

    private func delete(_ note: MemoryNote) {
        run { try memory.remove(id: note.id) }
    }

    private func run(_ action: () throws -> Void) {
        do { try action(); error = nil } catch { self.error = error.localizedDescription }
    }
}

struct NoteCard: View {
    let note: MemoryNote
    let bot: Bot
    let tint: Color
    let isEditing: Bool
    @Binding var editText: String
    let onEdit: () -> Void
    let onSave: () -> Void
    let onCancel: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(tint.opacity(0.8)).frame(width: 3)
            VStack(alignment: .leading, spacing: 6) {
                if isEditing {
                    TextField("Note", text: $editText, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...6)
                        .focused($focused)
                        .onSubmit(onSave)
                        .onExitCommand(perform: onCancel)
                        .onAppear { focused = true }
                    HStack {
                        Spacer()
                        Button("Cancel", action: onCancel).buttonStyle(MeepleButtonStyle())
                        Button("Save", action: onSave).buttonStyle(MeepleButtonStyle(primary: true))
                    }
                } else {
                    Text(note.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2, perform: onEdit)
                }
                HStack(spacing: 6) {
                    if note.source == .bot {
                        BotAvatar(bot: bot, size: 14)
                        Text("Saved by \(bot.name)")
                    } else {
                        Image(systemName: "person.fill")
                        Text("Added by you")
                    }
                    Text("·")
                    Text(timestamp)
                }
                .font(.caption).foregroundStyle(MeepleTheme.muted)
            }
            if !isEditing {
                HStack(spacing: 2) {
                    Button(action: onEdit) { Image(systemName: "pencil") }.help("Edit")
                    Button(action: onDelete) { Image(systemName: "trash") }.help("Delete this note")
                }
                .buttonStyle(.borderless)
                .opacity(hovering ? 1 : 0)
                .accessibilityHidden(!hovering)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(hovering || isEditing ? MeepleTheme.selection : MeepleTheme.field)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isEditing ? tint.opacity(0.7) : MeepleTheme.hairline)
        )
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
    }

    private var timestamp: String {
        let edited = note.updatedAt.timeIntervalSince(note.createdAt) > 1
        let when = (edited ? note.updatedAt : note.createdAt).formatted(.relative(presentation: .named))
        return edited ? "edited \(when)" : when
    }
}
