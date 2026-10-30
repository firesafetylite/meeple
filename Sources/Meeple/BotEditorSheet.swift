import SwiftUI
import MeepleCore
import MeepleUI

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
        model.bots
    }

    private var isCreate: Bool { editor == .create }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                BotAvatar(colorHex: colorHex, icon: icon, size: 40)
                Text(isCreate ? "New Bot" : "Edit Bot").font(.title2.bold())
            }

            BotGeneralForm(name: $name, job: $job, colorHex: $colorHex, icon: $icon,
                           teammates: $teammates, otherBots: otherBots)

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
        .frame(width: 520)
        .onAppear(perform: load)
    }

    private func load() {
        colorHex = BotPalette.colors[model.bots.count % BotPalette.colors.count]
        icon = MeepleIcon.suggested(index: model.bots.count).string
    }

    private func save() {
        do {
            try model.createBot(name: name, job: job, colorHex: colorHex, icon: icon,
                                allowedTeammates: otherBots.map(\.id).filter(teammates.contains))
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
