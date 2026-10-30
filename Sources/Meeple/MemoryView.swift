import SwiftUI
import MeepleCore

/// Every memory note of one bot: edit, add and delete.
struct MemoryView: View {
    let bot: Bot
    @ObservedObject var memory: BotMemory
    @Environment(\.dismiss) private var dismiss
    @State private var newText = ""
    @State private var edits: [UUID: String] = [:]
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                BotAvatar(colorHex: bot.colorHex, icon: bot.icon, size: 26)
                Text("\(bot.name)'s Memory").font(.title3.bold())
                Spacer()
                Text("\(memory.notes.count) notes").foregroundStyle(.secondary)
            }
            Text("These notes are added to \(bot.name)'s instructions in every chat. \(bot.name) can add and remove notes too.")
                .font(.callout)
                .foregroundStyle(.secondary)

            if memory.notes.isEmpty {
                Text("Nothing remembered yet.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                List {
                    ForEach(memory.notes) { note in
                        HStack(alignment: .top) {
                            TextField("Note", text: binding(for: note), axis: .vertical)
                                .lineLimit(1...4)
                                .onSubmit { save(note) }
                            Image(systemName: note.source == .bot ? "sparkles" : "person")
                                .foregroundStyle(.secondary)
                                .help(note.source == .bot ? "Saved by \(bot.name)" : "Added by you")
                            if let text = edits[note.id], text != note.text {
                                Button("Save") { save(note) }
                            }
                            Button(role: .destructive) { run { try memory.remove(id: note.id) } } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help("Delete this note")
                        }
                    }
                }
                .frame(minHeight: 200)
            }

            HStack {
                TextField("Add a note…", text: $newText)
                    .onSubmit(add)
                Button("Add", action: add)
                    .disabled(newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let error {
                Text(error).foregroundStyle(.red).font(.callout)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520, height: 480)
    }

    private func binding(for note: MemoryNote) -> Binding<String> {
        Binding(get: { edits[note.id] ?? note.text }, set: { edits[note.id] = $0 })
    }

    private func save(_ note: MemoryNote) {
        guard let text = edits[note.id] else { return }
        run {
            try memory.update(id: note.id, text: text)
            edits[note.id] = nil
        }
    }

    private func add() {
        run {
            try memory.add(newText, source: .user)
            newText = ""
        }
    }

    private func run(_ action: () throws -> Void) {
        do { try action(); error = nil }
        catch { self.error = error.localizedDescription }
    }
}
