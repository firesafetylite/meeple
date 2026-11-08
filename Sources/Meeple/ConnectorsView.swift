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
        VStack(alignment: .leading, spacing: 0) {
            header
            if connector.needsReauth { reauthBanner }
            else if let err = connector.lastError { errorLine(err) }
            Divider().padding(.vertical, 8)
            disclosure
        }
        .padding(.vertical, 10)
        .sheet(isPresented: $signingIn) {
            GitHubSignInSheet(manager: manager, connectorID: connector.id)
        }
    }

    /// The switch, name, host and the two actions. The URL used to sit under the name at full length next
    /// to a fixed-size Refresh button, which clipped it mid-word ("https://api.githubcop..."). Only the
    /// host is shown now; the full URL is in the tooltip and the disclosure.
    private var header: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { connector.enabled },
                                     set: { v in run { try manager.setEnabled(connector.id, v) } }))
                .toggleStyle(MeepleSwitchStyle())
                .labelsHidden()
                .accessibilityLabel("\(connector.name) turned on")
                .help(connector.enabled ? "Turn \(connector.name) off" : "Turn \(connector.name) on")

            VStack(alignment: .leading, spacing: 2) {
                Text(connector.name)
                    .font(.system(size: MeepleFont.field, weight: .medium))
                    .lineLimit(1)
                Text(host)
                    .font(.system(size: MeepleFont.caption))
                    .foregroundStyle(MeepleTheme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(connector.url)

            if manager.refreshing.contains(connector.id) {
                // Say what is happening rather than swapping the button for a spinner in place.
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Refreshing…").font(.system(size: MeepleFont.caption)).foregroundStyle(MeepleTheme.muted)
                }
            } else {
                Button("Refresh") { Task { await manager.refresh(connector.id) } }
                    .buttonStyle(MeepleButtonStyle())
                    .controlSize(.small)
                    .disabled(model.isPaused)
                    .help("Fetch this connector's tool list again")
            }
            Menu {
                if let url = URL(string: connector.url) {
                    Button("Open in Browser") { NSWorkspace.shared.open(url) }
                }
                Button("Copy URL") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(connector.url, forType: .string)
                }
                Divider()
                Button("Remove Connector…", role: .destructive) { run { try manager.remove(connector.id) } }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 22)
            .help("More for \(connector.name)")
        }
    }

    /// Just the host: "api.githubcopilot.com". Falls back to the raw string if it won't parse.
    private var host: String {
        URL(string: connector.url)?.host ?? connector.url
    }

    private var reauthBanner: some View {
        // Its own state, not a bare error: a rejected token has a fix and the user needs to see it.
        HStack(spacing: 8) {
            Label("Authorization expired", systemImage: "key.slash")
                .font(.caption).foregroundStyle(MeepleTheme.danger)
            Spacer(minLength: 8)
            Button("Reconnect…") { signingIn = true }
                .buttonStyle(MeepleButtonStyle())
                .controlSize(.small)
        }
        .padding(.top, 8)
    }

    private func errorLine(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.caption).foregroundStyle(MeepleTheme.danger)
            .lineLimit(3)
            .padding(.top, 8)
    }

    /// "46 tools" with the token and tool list underneath, so the row is one line until you want detail.
    private var disclosure: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 12) {
                tokenSection
                toolsSection
            }
            .padding(.top, 10)
        } label: {
            Label(connector.tools.isEmpty ? "No tools yet" : "\(connector.tools.count) tool\(connector.tools.count == 1 ? "" : "s")",
                  systemImage: "wrench.and.screwdriver")
                .font(.system(size: MeepleFont.caption))
                .foregroundStyle(MeepleTheme.muted)
        }
    }

    /// One field, one button. It used to read "Token / Token" because the section heading and the field
    /// label were the same word.
    private var tokenSection: some View {
        let signedIn = manager.hasToken(connector.id)
        let isGitHub = connector.url.contains("githubcopilot.com")
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: signedIn ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: MeepleFont.caption))
                    .foregroundStyle(signedIn ? MeepleTheme.muted : MeepleTheme.danger)
                Text(signedIn ? "Signed in" : "Not connected")
                    .font(.system(size: MeepleFont.caption, weight: .medium))
                    .foregroundStyle(signedIn ? MeepleTheme.muted : MeepleTheme.danger)
                Spacer(minLength: 8)
                if isGitHub {
                    // Signing in is the normal path on GitHub, so it sits beside the state, not the field.
                    Button(signedIn ? "Sign in again…" : "Sign in…") { signingIn = true }
                        .buttonStyle(MeepleButtonStyle())
                        .controlSize(.small)
                }
            }
            HStack(spacing: 8) {
                SecureField("", text: $newToken, prompt: Text(isGitHub ? "or paste a token" : "Paste a token"))
                    .textFieldStyle(.roundedBorder)
                Button("Save") {
                    run { try manager.setToken(newToken, for: connector.id); newToken = "" }
                }
                .buttonStyle(MeepleButtonStyle())
                .controlSize(.small)
                .disabled(newToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Tools").font(.system(size: MeepleFont.caption, weight: .semibold))
                .foregroundStyle(MeepleTheme.muted)
            if connector.tools.isEmpty {
                Text("Refresh to load this connector's tools.")
                    .font(.system(size: MeepleFont.caption)).foregroundStyle(MeepleTheme.muted)
            }
            // A busy connector has 46+ tools, so the list scrolls inside the card instead of pushing the
            // rest of Settings off the page. Clipping would hide tools with no way to reach them.
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(connector.tools, id: \.name) { t in
                        toolRow(t)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 240)
        }
    }

    /// One tool: a risk mark, the name, and a plain-language note for the risky ones.
    private func toolRow(_ t: MCPToolInfo) -> some View {
        let risky = ConnectorRisk.classify(t) == .risky
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: risky ? "hand.raised" : "eye")
                .font(.system(size: 10))
                .foregroundStyle(risky ? MeepleTheme.danger : MeepleTheme.muted)
                .frame(width: 12)
            Text(t.name)
                .font(.system(size: MeepleFont.caption, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if risky {
                Text("asks first")
                    .font(.system(size: MeepleFont.caption))
                    .foregroundStyle(MeepleTheme.muted)
            }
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
            Text(github ? "Add GitHub" : "Add Connector").font(.system(size: MeepleFont.title, weight: .semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if github {
                        Text("Sign in with GitHub and approve the scopes you want the bots to have. The token is stored only in Meeple's private secrets file, and you can revoke it on GitHub at any time.")
                            .font(.system(size: MeepleFont.small)).foregroundStyle(MeepleTheme.muted)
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
        .frame(width: MeepleMetrics.sheetWidth)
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
            Text("Sign in with GitHub").font(.system(size: MeepleFont.title, weight: .semibold))

            switch phase {
            case .starting:
                ProgressView().controlSize(.small)
                Text("Asking GitHub for a code…").font(.system(size: MeepleFont.small)).foregroundStyle(MeepleTheme.muted)

            case .waiting(let challenge):
                VStack(spacing: 10) {
                    Text("Enter this code on GitHub:")
                        .font(.system(size: MeepleFont.small)).foregroundStyle(MeepleTheme.muted)
                    Text(challenge.userCode)
                        .font(.system(size: 28, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: MeepleMetrics.rowRadius).fill(MeepleTheme.field))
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
                            .font(.system(size: MeepleFont.small)).foregroundStyle(MeepleTheme.muted)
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
        .frame(width: MeepleMetrics.sheetWidth)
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
