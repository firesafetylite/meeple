import SwiftUI
import MeepleCore

/// Create or edit a bot: name, job, color, icon.
struct BotEditorSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let editor: UIState.Editor

    @State private var name = ""
    @State private var job = ""
    @State private var colorHex = BotPalette.defaultHex
    @State private var icon = BotIcons.defaultIcon
    @State private var error: String?
    @State private var teammates: Set<UUID> = []

    private var otherBots: [Bot] {
        model.bots.filter { bot in
            if case .edit(let id) = editor { return bot.id != id }
            return true
        }
    }

    private var isCreate: Bool { editor == .create }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                BotAvatar(colorHex: colorHex, icon: icon, size: 40)
                Text(isCreate ? "New Bot" : "Edit Bot").font(.title2.bold())
            }

            Form {
                TextField("Name", text: $name, prompt: Text("e.g. Planner"))
                TextField("Job", text: $job, prompt: Text("One or two sentences, e.g. Helps me plan my week."), axis: .vertical)
                    .lineLimit(2...4)
            }
            .formStyle(.columns)

            Text("Color").font(.headline)
            HStack(spacing: 10) {
                ForEach(BotPalette.colors, id: \.self) { hex in
                    Button { colorHex = hex } label: {
                        Circle()
                            .fill(Color(hex: hex))
                            .frame(width: 24, height: 24)
                            .overlay(Circle().strokeBorder(Color.primary, lineWidth: hex == colorHex ? 2 : 0))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Color \(hex)")
                }
            }

            Text("Icon").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 8), count: 6), alignment: .leading, spacing: 8) {
                ForEach(BotIcons.all, id: \.self) { name in
                    Button { icon = name } label: {
                        Image(systemName: name)
                            .frame(width: 30, height: 30)
                            .background(RoundedRectangle(cornerRadius: 6)
                                .fill(name == icon ? Color(hex: colorHex).opacity(0.25) : Color.clear))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name)
                }
            }

            Text("Allowed teammates").font(.headline)
            if otherBots.isEmpty {
                Text("No other bots yet.").font(.callout).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(otherBots) { other in
                        Toggle(other.name, isOn: Binding(
                            get: { teammates.contains(other.id) },
                            set: { on in if on { teammates.insert(other.id) } else { teammates.remove(other.id) } }))
                    }
                }
                Text("This bot may hand tasks to these bots and get one reply. Default: none.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if let error {
                Text(error).foregroundStyle(.red).font(.callout)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isCreate ? "Create" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear(perform: load)
    }

    private func load() {
        if case .edit(let id) = editor, let bot = model.bot(id) {
            name = bot.name
            job = bot.job
            colorHex = bot.colorHex
            icon = bot.icon
            teammates = Set(bot.allowedTeammates)
        } else {
            colorHex = BotPalette.colors[model.bots.count % BotPalette.colors.count]
        }
    }

    private func save() {
        do {
            switch editor {
            case .create:
                try model.createBot(name: name, job: job, colorHex: colorHex, icon: icon,
                                    allowedTeammates: otherBots.map(\.id).filter(teammates.contains))
            case .edit(let id):
                try model.updateBot(id: id, name: name, job: job, colorHex: colorHex, icon: icon,
                                    allowedTeammates: otherBots.map(\.id).filter(teammates.contains))
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
