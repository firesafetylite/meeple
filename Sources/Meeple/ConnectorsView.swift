import AppKit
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
    @State private var signingIn = false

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
            if connector.needsReauth {
                // Its own state, not a bare error: a rejected token has a fix and the user needs to see it.
                HStack(spacing: 8) {
                    Label("Authorization expired", systemImage: "key.slash")
                        .font(.caption).foregroundStyle(MeepleTheme.danger)
                    Button("Reconnect…") { signingIn = true }
                        .buttonStyle(MeepleButtonStyle())
                        .controlSize(.small)
                    Spacer()
                }
            } else if let err = connector.lastError {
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
        .sheet(isPresented: $signingIn) {
            GitHubSignInSheet(manager: manager, connectorID: connector.id)
        }
    }

    private func run(_ f: () throws -> Void) {
        do { try f(); error = nil } catch let e { error = e.localizedDescription }
    }
}

/// Wraps a connector id so `.sheet(item:)` can present on it.
private struct SignInTarget: Identifiable { let id: UUID }

struct AddConnectorSheet: View {
    @EnvironmentObject var model: AppModel
    let github: Bool
    @ObservedObject var manager: ConnectorManager
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var token = ""
    @State private var error: String?
    @State private var creating = false
    /// Set once the connector exists, which is when the sign-in sheet can be shown for it.
    @State private var signInTarget: UUID?

    var body: some View {
        VStack(spacing: 14) {
            Text(github ? "Add GitHub" : "Add Connector").font(.system(size: 15, weight: .semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if github {
                        Text("Sign in with GitHub and approve the scopes you want the bots to have. The token is stored only in Meeple's private secrets file, and you can revoke it on GitHub at any time.")
                            .font(.system(size: 12.5)).foregroundStyle(MeepleTheme.muted)
                    }
                    FormGroup {
                        if !github {
                            FormRow("Name") { TextField("", text: $name, prompt: Text("e.g. Notes")).textFieldStyle(.plain).multilineTextAlignment(.trailing) }
                            FormRow("URL") { TextField("", text: $url, prompt: Text("https://…")).textFieldStyle(.plain).multilineTextAlignment(.trailing) }
                        }
                        if github {
                            // Signing in creates the connector, so the token field is the fallback for
                            // people whose org blocks OAuth apps but allows PATs.
                            FormRow("Token") {
                                SecureField("", text: $token, prompt: Text("Personal access token"))
                                    .textFieldStyle(.plain).multilineTextAlignment(.trailing)
                            }
                        } else {
                            FormRow("Token") {
                                SecureField("", text: $token, prompt: Text("Optional"))
                                    .textFieldStyle(.plain).multilineTextAlignment(.trailing)
                            }
                        }
                    }
                }
            }
            if github {
                // Signing in is the primary way in; the token field below it is the fallback, so it gets the
                // prominent button while "Add" handles the token path.
                Button {
                    signIn()
                } label: {
                    Label("Sign in with GitHub", systemImage: "person.badge.key")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(MeepleButtonStyle())
                .controlSize(.large)
                .disabled(creating)
            }
            if let error { Text(error).foregroundStyle(MeepleTheme.danger).font(.callout).frame(maxWidth: .infinity, alignment: .leading) }
            SheetFooter(primaryTitle: "Add", primaryDisabled: github ? token.isEmpty : (name.isEmpty || url.isEmpty),
                        onCancel: { dismiss() }, onPrimary: add)
        }
        .padding(MeepleMetrics.sheetInsets)
        .frame(width: 420)
        .frame(minHeight: 300, idealHeight: 460, maxHeight: 640)
        .sheet(item: Binding(get: { signInTarget.map(SignInTarget.init) },
                             set: { if $0 == nil { signInTarget = nil } })) { target in
            GitHubSignInSheet(manager: manager, connectorID: target.id,
                              onFinish: { dismiss() })
        }
        .background(MeepleTheme.window)
        .foregroundStyle(MeepleTheme.text)
    }

    /// Creates the connector, then opens the sign-in sheet for it. If sign-in is cancelled the connector
    /// stays, without a token, so the user can paste one instead rather than starting over.
    private func signIn() {
        creating = true
        defer { creating = false }
        do {
            let ids = model.bots.map(\.id)
            let c = try manager.addGitHub(token: nil, allowedBotIDs: ids)
            signInTarget = c.id
        } catch let e { error = e.localizedDescription }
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

/// "Sign in with GitHub": shows the code, opens the browser, waits for approval, saves the token.
///
/// Device Flow, so nothing is listening on a port and there is no redirect to get wrong. The code is shown
/// large and selectable because the user has to type it into GitHub.
struct GitHubSignInSheet: View {
    @ObservedObject var manager: ConnectorManager
    let connectorID: UUID
    /// Called when the user is done, so a parent sheet can close too.
    var onFinish: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private enum Phase: Equatable {
        case starting
        case waiting(GitHubDeviceAuth.Challenge)
        case done
        case failed(String)
    }

    @State private var phase: Phase = .starting
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 16) {
            Text("Sign in with GitHub").font(.system(size: 15, weight: .semibold))

            switch phase {
            case .starting:
                ProgressView().controlSize(.small)
                Text("Asking GitHub for a code…").font(.system(size: 12.5)).foregroundStyle(MeepleTheme.muted)

            case .waiting(let challenge):
                VStack(spacing: 10) {
                    Text("Enter this code on GitHub:")
                        .font(.system(size: 12.5)).foregroundStyle(MeepleTheme.muted)
                    Text(challenge.userCode)
                        .font(.system(size: 28, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(MeepleTheme.field))
                    HStack(spacing: 8) {
                        Button("Open GitHub") { openURL(challenge.verificationURL) }
                            .buttonStyle(MeepleButtonStyle())
                        Button("Copy code") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(challenge.userCode, forType: .string)
                        }
                        .buttonStyle(MeepleButtonStyle())
                    }
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Waiting for you to approve it…")
                            .font(.system(size: 12)).foregroundStyle(MeepleTheme.muted)
                    }
                }

            case .done:
                Label("Connected.", systemImage: "checkmark.circle").foregroundStyle(MeepleTheme.text)

            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(MeepleTheme.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                if case .failed = phase {
                    Button("Try Again") { start() }.buttonStyle(MeepleButtonStyle())
                }
                Spacer()
                Button(phase == .done ? "Done" : "Cancel") {
                    task?.cancel()
                    dismiss()
                    onFinish?()
                }
                .buttonStyle(MeepleButtonStyle())
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(MeepleMetrics.sheetInsets)
        .frame(width: 420)
        .background(MeepleTheme.window)
        .foregroundStyle(MeepleTheme.text)
        .onAppear(perform: start)
        .onDisappear { task?.cancel() }
    }

    private func start() {
        task?.cancel()
        phase = .starting
        task = Task {
            do {
                let challenge = try await GitHubDeviceAuth.start()
                guard !Task.isCancelled else { return }
                phase = .waiting(challenge)
                // The browser is opened for them, but the button stays in case it doesn't come to the front.
                openURL(challenge.verificationURL)
                let token = try await GitHubDeviceAuth.waitForToken(challenge)
                guard !Task.isCancelled else { return }
                if let problem = manager.reconnect(connectorID, token: token) {
                    phase = .failed(problem)
                } else {
                    phase = .done
                    Task { await manager.refresh(connectorID) }
                }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }
}
