import SwiftUI
import MeepleCore
import MeepleUI

/// Lists MCP connectors: add by URL (+ optional token kept only in Keychain), turn on/off,
/// choose which bots may use each one, refresh its tool list, or remove it.
struct ConnectorsView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var manager: ConnectorManager
    @Environment(\.dismiss) private var dismiss
    @State private var adding: AddRequest?
    @State private var selection: UUID?
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Connectors").font(.title2.bold())
                Spacer()
                Menu("Add") {
                    Button("Custom MCP server…") { adding = AddRequest(github: false) }
                    Button("GitHub…") { adding = AddRequest(github: true) }
                }
                .fixedSize()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding()
            Divider()
            if manager.connectors.isEmpty {
                ContentUnavailableView("No connectors yet", systemImage: "point.3.connected.trianglepath.dotted",
                                       description: Text("Add an MCP server to give chosen bots extra tools. Tools that can change or send things always ask you first."))
            } else {
                List(manager.connectors) { c in
                    ConnectorRow(connector: c, manager: manager, error: $error)
                        .environmentObject(model)
                }
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(.red).padding(8)
            }
        }
        .frame(minWidth: 620, minHeight: 440)
        .sheet(item: $adding) { req in
            AddConnectorSheet(github: req.github, manager: manager).environmentObject(model)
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
                    .toggleStyle(.switch).labelsHidden()
                VStack(alignment: .leading) {
                    Text(connector.name).font(.headline)
                    Text(connector.url).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                if manager.refreshing.contains(connector.id) { ProgressView().controlSize(.small) }
                Button("Refresh Tools") { Task { await manager.refresh(connector.id) } }
                    .disabled(model.isPaused || manager.refreshing.contains(connector.id))
                Button(role: .destructive) { run { try manager.remove(connector.id) } } label: { Image(systemName: "trash") }
                    .help("Remove this connector and its saved token")
            }
            if let err = connector.lastError {
                Label(err, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Bots that may use it").font(.subheadline.bold())
                    if model.bots.isEmpty { Text("No bots yet.").font(.caption) }
                    ForEach(model.bots) { bot in
                        Toggle(bot.name, isOn: Binding(
                            get: { connector.allowedBotIDs.contains(bot.id) },
                            set: { v in run { try manager.setAllowed(connector.id, botID: bot.id, v) } }))
                    }
                    Text("Token").font(.subheadline.bold())
                    HStack {
                        SecureField("Token", text: $newToken,
                                    prompt: Text(manager.hasToken(connector.id) ? "Saved in Keychain" : "Optional bearer token"))
                        Button("Save") { run { try manager.setToken(newToken, for: connector.id); newToken = "" } }
                            .disabled(newToken.isEmpty)
                    }
                    Text("Tools (\(connector.tools.count))").font(.subheadline.bold())
                    ForEach(connector.tools, id: \.name) { t in
                        let risky = ConnectorRisk.classify(t) == .risky
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: risky ? "hand.raised" : "eye").foregroundStyle(risky ? .orange : .secondary)
                            Text(t.name).font(.callout.monospaced())
                            Text(risky ? "asks first" : "read-only").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.leading, 4)
            } label: {
                Text("\(connector.allowedBotIDs.count) bot(s) · \(connector.tools.count) tool(s)")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func run(_ f: () throws -> Void) {
        do { try f(); error = nil } catch let e { error = e.localizedDescription }
    }
}

private struct AddConnectorSheet: View {
    @EnvironmentObject var model: AppModel
    let github: Bool
    @ObservedObject var manager: ConnectorManager
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var token = ""
    @State private var allowed: Set<UUID> = []
    @State private var error: String?

    var body: some View {
        Form {
            if github {
                Text("Paste a GitHub personal access token. It's stored only in your Keychain. A fine-grained token with read-only access is safest.")
                    .font(.callout)
                LabeledContent("Server", value: ConnectorManager.gitHubPresetURL)
            } else {
                TextField("Name", text: $name)
                TextField("Server URL (https://…)", text: $url)
            }
            SecureField(github ? "Personal access token" : "Bearer token (optional)", text: $token)
            Section("Bots that may use it") {
                ForEach(model.bots) { bot in
                    Toggle(bot.name, isOn: Binding(get: { allowed.contains(bot.id) },
                                                   set: { if $0 { allowed.insert(bot.id) } else { allowed.remove(bot.id) } }))
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") { add() }.keyboardShortcut(.defaultAction)
                    .disabled(github ? token.isEmpty : (name.isEmpty || url.isEmpty))
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .padding()
    }

    private func add() {
        do {
            let ids = Array(allowed)
            let t = token.isEmpty ? nil : token
            let c = github ? try manager.addGitHub(token: t, allowedBotIDs: ids)
                           : try manager.add(name: name, url: url, token: t, allowedBotIDs: ids)
            token = ""
            Task { await manager.refresh(c.id) }
            dismiss()
        } catch let e { error = e.localizedDescription }
    }
}
