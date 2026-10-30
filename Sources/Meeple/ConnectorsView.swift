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
        VStack(spacing: 14) {
            HStack {
                Text("Connectors").font(.system(size: 15, weight: .semibold))
                Spacer()
                Menu("Add") {
                    Button("Custom MCP server…") { adding = AddRequest(github: false) }
                    Button("GitHub…") { adding = AddRequest(github: true) }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .foregroundStyle(MeepleTheme.text)
            }
            if manager.connectors.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 26)).foregroundStyle(MeepleTheme.muted)
                    Text("No connectors yet").font(.system(size: 14, weight: .semibold))
                    Text("Add an MCP server to give chosen bots extra tools. Tools that can change or send things always ask you first.")
                        .font(.system(size: 12.5)).foregroundStyle(MeepleTheme.muted).multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    FormGroup {
                        ForEach(manager.connectors) { c in
                            ConnectorRow(connector: c, manager: manager, error: $error)
                                .environmentObject(model)
                        }
                    }
                }
                .scrollIndicators(.automatic)
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(MeepleTheme.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(MeepleButtonStyle(primary: true))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(EdgeInsets(top: 16, leading: 22, bottom: 14, trailing: 22))
        .frame(width: 520)
        .frame(minHeight: 340, idealHeight: 480, maxHeight: 700)
        .background(MeepleTheme.window)
        .foregroundStyle(MeepleTheme.text)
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
                    Text("Bots that may use it").font(.system(size: 12, weight: .semibold))
                    if model.bots.isEmpty { Text("No bots yet.").font(.caption) }
                    ForEach(model.bots) { bot in
                        Toggle(bot.name, isOn: Binding(
                            get: { connector.allowedBotIDs.contains(bot.id) },
                            set: { v in run { try manager.setAllowed(connector.id, botID: bot.id, v) } }))
                            .toggleStyle(MeepleSwitchStyle())
                    }
                    Text("Token").font(.system(size: 12, weight: .semibold))
                    HStack {
                        SecureField("Token", text: $newToken,
                                    prompt: Text(manager.hasToken(connector.id) ? "Saved in Keychain" : "Optional bearer token"))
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
                Text("\(connector.allowedBotIDs.count) bot(s) · \(connector.tools.count) tool(s)")
                    .font(.system(size: 11.5)).foregroundStyle(MeepleTheme.muted)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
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
        VStack(spacing: 14) {
            Text(github ? "Add GitHub" : "Add Connector").font(.system(size: 15, weight: .semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if github {
                        Text("Paste a GitHub personal access token. It's stored only in your Keychain. A fine-grained token with read-only access is safest.")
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
                    if !model.bots.isEmpty {
                        Text("Bots that may use it").font(.system(size: 12, weight: .semibold)).foregroundStyle(MeepleTheme.muted)
                        FormGroup {
                            ForEach(model.bots) { bot in
                                Toggle(bot.name, isOn: Binding(get: { allowed.contains(bot.id) },
                                                               set: { if $0 { allowed.insert(bot.id) } else { allowed.remove(bot.id) } }))
                                    .toggleStyle(MeepleSwitchStyle())
                                    .padding(.horizontal, 12).frame(minHeight: 36)
                            }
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
