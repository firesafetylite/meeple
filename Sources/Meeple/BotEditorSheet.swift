import SwiftUI
import MeepleCore
import MeepleUI

/// New Bot sheet, laid out like Edit Bot.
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
    @State private var messaging = false

    var body: some View {
        VStack(spacing: 14) {
            ScrollView {
                BotGeneralForm(title: "New Bot", name: $name, job: $job, colorHex: $colorHex, icon: $icon,
                               messaging: $messaging, teammates: $teammates, otherBots: model.bots) {
                    ModelRow(modelName: model.settings.model)
                }
            }
            .scrollIndicators(.automatic)
            if let error {
                Text(error).foregroundStyle(MeepleTheme.danger).font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            SheetFooter(primaryTitle: "Create",
                        primaryDisabled: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        onCancel: { dismiss() }, onPrimary: save)
        }
        .padding(EdgeInsets(top: 16, leading: 22, bottom: 14, trailing: 22))
        .frame(width: 420)
        .frame(minHeight: 360, idealHeight: 620, maxHeight: 720)
        .background(MeepleTheme.window)
        .onAppear(perform: load)
    }

    private func load() {
        colorHex = BotPalette.colors[model.bots.count % BotPalette.colors.count]
        icon = MeepleIcon.suggested(index: model.bots.count).string
    }

    private func save() {
        do {
            let picked = messaging ? teammates : []
            try model.createBot(name: name, job: job, colorHex: colorHex, icon: icon,
                                allowedTeammates: model.bots.map(\.id).filter(picked.contains))
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
