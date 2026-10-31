import SwiftUI
import MeepleCore
import MeepleUI

/// Settings section for MCP connectors: add by URL (+ optional token kept only in the private secrets file),
/// turn on/off, refresh the tool list, or remove. Connectors apply to every bot.
struct ConnectorsSection: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var manager: ConnectorManager
    @State private var adding: AddRequest?
    @State private var error: String?

    var body: some View {
        Section("Connectors") {
            Text("Connectors give every bot extra tools. Tools that can change or send things always ask you first.")
                .font(.caption).foregroundStyle(.secondary)
            if manager.connectors.isEmpty {
                Text("No connectors yet").foregroundStyle(.secondary)
            }
            ForEach(manager.connectors) { c in
                ConnectorRow(connector: c, manager: manager, error: $error)
                    .environmentObject(model)
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(MeepleTheme.danger)
            }
            Menu("Add Connector") {
                Button("Custom MCP server…") { adding = AddRequest(github: false) }
                Button("GitHub…") { adding = AddRequest(github: true) }
            }
            .sheet(item: $adding) { req in
                AddConnectorSheet(github: req.github, manager: manager).environmentObject(model)
            }
        }
    }

    struct AddRequest: Identifiable { let id = UUID(); let github: Bool }
}

private struct ConnectorRow: View {
    @EnvironmentObject var model: AppModel
    let connector: Connector
    @ObservedObject var manager: ConnectorManager
    @Binding var error: String?
    @State private var newToken = ""
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("", isOn: Binding(get: { connector.enabled },
                                         set: { v in run { try manager.setEnabled(connector.id, v) } }))
                    .toggleStyle(MeepleSwitchStyle()).labelsHidden()
                VStack(alignment: .leading) {
                    Text(connector.name).font(.system(size: 13.5, weight: .medium))
                    Text(connector.url).font(.system(size: 11.5)).foregroundStyle(MeepleTheme.muted).lineLimit(1).textSelection(.enabled)
                }
                Spacer()
                if manager.refreshing.contains(connector.id) { ProgressView().controlSize(.small) }
                Button("Refresh") { Task { await manager.refresh(connector.id) } }
                    .buttonStyle(MeepleButtonStyle())
                    .disabled(model.isPaused || manager.refreshing.contains(connector.id))
                Button { run { try manager.remove(connector.id) } } label: { Image(systemName: "trash") }
                    .buttonStyle(MeepleQuietButtonStyle())
                    .help("Remove this connector and its saved token")
            }
            if let err = connector.lastError {
                Label(err, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(MeepleTheme.danger)
            }
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Token").font(.system(size: 12, weight: .semibold))
                    HStack {
                        SecureField("Token", text: $newToken,
                                    prompt: Text(manager.hasToken(connector.id) ? "Token saved" : "Optional bearer token"))
                            .textFieldStyle(.plain)
                        Button("Save") { run { try manager.setToken(newToken, for: connector.id); newToken = "" } }
                            .buttonStyle(MeepleButtonStyle())
                            .disabled(newToken.isEmpty)
                    }
                    Text("Tools (\(connector.tools.count))").font(.system(size: 12, weight: .semibold))
                    ForEach(connector.tools, id: \.name) { t in
                        let risky = ConnectorRisk.classify(t) == .risky
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: risky ? "hand.raised" : "eye").foregroundStyle(risky ? MeepleTheme.danger : MeepleTheme.muted)
                            Text(t.name).font(.callout.monospaced())
                            Text(risky ? "asks first" : "read-only").font(.caption).foregroundStyle(MeepleTheme.muted)
                        }
                    }
                }
                .padding(.leading, 4)
            } label: {
                Text("\(connector.tools.count) tool(s)")
                    .font(.system(size: 11.5)).foregroundStyle(MeepleTheme.muted)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func run(_ f: () throws -> Void) {
        do { try f(); error = nil } catch let e { error = e.localizedDescription }
    }
}

struct AddConnectorSheet: View {
    @EnvironmentObject var model: AppModel
    let github: Bool
    @ObservedObject var manager: ConnectorManager
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var token = ""
    @State private var error: String?

    var body: some View {
        VStack(spacing: 14) {
            Text(github ? "Add GitHub" : "Add Connector").font(.system(size: 15, weight: .semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if github {
                        Text("Paste a GitHub personal access token. It's stored only in Meeple's private secrets file. A fine-grained token with read-only access is safest.")
                            .font(.system(size: 12.5)).foregroundStyle(MeepleTheme.muted)
                    }
                    FormGroup {
                        if !github {
                            FormRow("Name") { TextField("", text: $name, prompt: Text("e.g. Notes")).textFieldStyle(.plain).multilineTextAlignment(.trailing) }
                            FormRow("URL") { TextField("", text: $url, prompt: Text("https://…")).textFieldStyle(.plain).multilineTextAlignment(.trailing) }
                        }
                        FormRow(github ? "Token" : "Token") {
                            SecureField("", text: $token, prompt: Text(github ? "Personal access token" : "Optional"))
                                .textFieldStyle(.plain).multilineTextAlignment(.trailing)
                        }
                    }
                }
            }
            if let error { Text(error).foregroundStyle(MeepleTheme.danger).font(.callout).frame(maxWidth: .infinity, alignment: .leading) }
            SheetFooter(primaryTitle: "Add", primaryDisabled: github ? token.isEmpty : (name.isEmpty || url.isEmpty),
                        onCancel: { dismiss() }, onPrimary: add)
        }
        .padding(EdgeInsets(top: 16, leading: 22, bottom: 14, trailing: 22))
        .frame(width: 420)
        .frame(minHeight: 300, idealHeight: 460, maxHeight: 640)
        .background(MeepleTheme.window)
        .foregroundStyle(MeepleTheme.text)
    }

    private func add() {
        do {
            let ids = model.bots.map(\.id)
            let t = token.isEmpty ? nil : token
            let c = github ? try manager.addGitHub(token: t, allowedBotIDs: ids)
                           : try manager.add(name: name, url: url, token: t, allowedBotIDs: ids)
            token = ""
            Task { await manager.refresh(c.id) }
            dismiss()
        } catch let e { error = e.localizedDescription }
    }
}
