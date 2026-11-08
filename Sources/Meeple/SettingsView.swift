import SwiftUI
import MeepleCore
import MeepleUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var keyField = ""
    @State private var modelName = ""
    @State private var baseURL = ""
    @State private var thinking = ThinkingLevel.auto
    @State private var modelList: [String] = []
    @State private var loadingModels = false
    @State private var modelListNote: String?
    @AppStorage("meeple.appearance") private var appearance = AppearanceChoice.system.rawValue
    @State private var status: String?
    @State private var limits = TeamLimits()
    @EnvironmentObject var loginItem: LoginItemController
    @State private var notificationProblem: String?

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppearanceChoice.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
            }
            Section("Chat") {
                Picker("Show tool calls", selection: Binding(
                    get: { model.settings.toolCallDisplay },
                    set: { d in
                        do { try model.setToolCallDisplay(d) } catch { status = error.localizedDescription }
                    })) {
                    ForEach(ToolCallDisplay.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("Hidden hides routine tool activity; approvals and problems always show. The Activity Log (⇧⌘L) records everything.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("API key") {
                SecureField("API key", text: $keyField, prompt: Text(model.hasAPIKey ? "Saved" : "Paste your key"))
                HStack {
                    Button("Save Key") {
                        do {
                            try model.setAPIKey(keyField)
                            keyField = ""
                            status = "Key saved."
                        } catch { status = error.localizedDescription }
                    }
                    .disabled(keyField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if model.hasAPIKey {
                        Button("Remove Key", role: .destructive) {
                            do { try model.removeAPIKey(); status = "Key removed." }
                            catch { status = error.localizedDescription }
                        }
                    }
                }
                Text("Works with any key for the API address below.\n\nIt is stored in a private file in Meeple's data folder that only your Mac user can read, so macOS never asks for your password.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("API address and model") {
                TextField("API address", text: $baseURL, prompt: Text(AppSettings.defaultBaseURL))
                if modelList.isEmpty {
                    TextField("Model", text: $modelName, prompt: Text(AppSettings.defaultModel))
                } else {
                    Picker("Model", selection: $modelName) {
                        if !modelList.contains(modelName) { Text(modelName).tag(modelName) }
                        ForEach(modelList, id: \.self) { Text($0).tag($0) }
                    }
                }
                HStack {
                    Button(loadingModels ? "Loading…" : (modelList.isEmpty ? "Load Model List" : "Refresh List")) { loadModels() }
                        .disabled(!model.hasAPIKey || loadingModels)
                    if let modelListNote { Text(modelListNote).font(.caption).foregroundStyle(.secondary) }
                }
                Picker("Thinking", selection: $thinking) {
                    ForEach(ThinkingLevel.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Text("Auto thinks more for long or tool-using requests, and less for quick chat.\n\nOnly models that support a reasoning setting use it; others ignore it.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Any OpenAI-compatible API works: https://api.openai.com/v1, a local server like http://localhost:11434/v1, or xAI. Meeple adds /chat/completions to the address.\n\nLeave the address empty to use xAI.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Save") {
                    do { try model.updateSettings(model: modelName, baseURL: baseURL, thinkingLevel: thinking); status = "Settings saved." }
                    catch { status = error.localizedDescription }
                }
            }
            ConnectorsSection(manager: model.connectors)
            Section("Team and daily budget") {
                Stepper("Hand-offs per task: \(limits.maxHopsPerTask)", value: $limits.maxHopsPerTask, in: 1...50)
                Stepper("Messages per bot per hour: \(limits.maxSendsPerHour)", value: $limits.maxSendsPerHour, in: 1...1000)
                Stepper("Same message allowed between two bots: \(limits.loopRepeatLimit)×", value: $limits.loopRepeatLimit, in: 1...20)
                TextField("Model requests per day (0 = no cap)", value: $limits.dailyRequestLimit, format: .number)
                TextField("Estimated tokens per day (0 = no cap)", value: $limits.dailyTokenLimit, format: .number)
                Text("Today: \(model.usage.usage.requests) requests, about \(model.usage.usage.tokens) tokens.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Save Limits") {
                    do { try model.updateLimits(limits); limits = model.settings.limits; status = "Limits saved." }
                    catch { status = error.localizedDescription }
                }
            }
            Section("Running commands") {
                Toggle("Keep bot commands in a sandbox", isOn: Binding(
                    get: { model.settings.commandSandbox },
                    set: { on in
                        do { try model.setCommandSandbox(on); status = on ? "Sandbox on." : "Sandbox off. Approved commands can now change anything you can." }
                        catch { status = error.localizedDescription }
                    }))
                Text(model.settings.commandSandbox
                     ? "Bots can run commands only after you approve each one. With the sandbox on, a command can only change files in that bot's own workspace folder, and can't read Meeple's data or your SSH keys."
                     : "The sandbox is off. Each command still needs your approval, but once approved it runs with all your access: it can change or delete any of your files and use your logins.")
                    .font(.caption)
                    .foregroundStyle(model.settings.commandSandbox ? Color.secondary : MeepleTheme.danger)
            }
            Section("Tool steps") {
                Picker("Max tool steps per reply", selection: Binding(
                    get: { model.settings.maxToolSteps },
                    set: { n in
                        do { try model.setMaxToolSteps(n); status = "Bots can now use up to \(n) tool steps per reply." }
                        catch { status = error.localizedDescription }
                    })) {
                    ForEach(AppSettings.maxToolStepChoices, id: \.self) { Text("\($0)").tag($0) }
                    if !AppSettings.maxToolStepChoices.contains(model.settings.maxToolSteps) {
                        Text("\(model.settings.maxToolSteps)").tag(model.settings.maxToolSteps)
                    }
                }
                Text("How many rounds of tools (searches, page reads, commands…) a bot may use before it stops, sums up what it found, and offers Continue. Budget limits still apply.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Retries") {
                Toggle("Retry failed messages", isOn: Binding(
                    get: { model.settings.autoRetryEnabled },
                    set: { on in
                        do { try model.setAutoRetry(on) }
                        catch { status = error.localizedDescription }
                    }))
                Text("When a request fails, try again up to \(AppSettings.maxAutoRetries) more times before showing the error. Only for failures that might pass on a second try, such as rate limits or a dropped connection. A rejected key, an unknown model or a missing endpoint fails immediately.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("File access") {
                Toggle("Let bots use files outside their workspace", isOn: Binding(
                    get: { model.settings.allowOutsideWorkspace },
                    set: { on in
                        do { try model.setAllowOutsideWorkspace(on); status = on ? "Bots can now use paths outside their workspace." : "Bots are limited to their workspace." }
                        catch { status = error.localizedDescription }
                    }))
                Text(model.settings.allowOutsideWorkspace
                     ? "File tools accept paths like ../notes.txt, ~/Documents/x.py or /tmp/x. Writing still needs approval unless you always allow it. Meeple's own data, your SSH keys and other secret folders stay off limits."
                     : "File tools only work inside each bot's own workspace folder. Paths with .. or starting with / or ~ are refused.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Approvals") {
                Toggle("Always allow everything (never ask)", isOn: Binding(
                    get: { model.settings.alwaysAllowAll },
                    set: { on in
                        do { try model.setAlwaysAllowAll(on); status = on ? "Bots will no longer ask before acting." : "Bots will ask again." }
                        catch { status = error.localizedDescription }
                    }))
                Text(model.settings.alwaysAllowAll
                     ? "Every bot action that used to need approval now runs on its own, including commands, file writes and connector actions that change things."
                     : "Otherwise each risky action shows a card. Pressing “Always allow” on a card turns approvals off for just that tool, and it shows up below.")
                    .font(.caption)
                    .foregroundStyle(model.settings.alwaysAllowAll ? MeepleTheme.danger : Color.secondary)
                ForEach(model.settings.alwaysAllow.sorted(), id: \.self) { name in
                    HStack {
                        Text(name).font(.system(size: MeepleFont.small, design: .monospaced))
                        Spacer()
                        Button("Ask again") { try? model.setAlwaysAllow(tool: name, false) }
                    }
                }
            }
            Section("Group chats") {
                Toggle("Smart group replies", isOn: Binding(
                    get: { model.settings.smartGroupReplies },
                    set: { on in
                        do { try model.setSmartGroupReplies(on) } catch { status = error.localizedDescription }
                    }))
                Text(model.settings.smartGroupReplies
                     ? "Only the bot a message is for answers, unless you name several bots or ask everyone. Each group's \"Bots reply\" setting applies."
                     : "Every bot answers every message in all group chats. Each group's \"Bots reply\" setting is ignored.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Think before replying", isOn: Binding(
                    get: { model.settings.thinkBeforeReplying },
                    set: { on in
                        do { try model.setThinkBeforeReplying(on) } catch { status = error.localizedDescription }
                    }))
                Text("Bots privately plan before talking. Turn off to save tokens.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Bots can ping each other", isOn: Binding(
                    get: { model.settings.botsCanPing },
                    set: { on in
                        do { try model.setBotsCanPing(on) } catch { status = error.localizedDescription }
                    }))
                Text(model.settings.botsCanPing
                     ? "When a bot @mentions another bot in a group chat, that bot gets one turn to answer (at most 3 bot-to-bot replies per message)."
                     : "Bots' @mentions are just names. Only your messages decide who answers.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Quick launcher") {
                Toggle("Open the quick launcher with \(QuickLauncher.hotKeyText)", isOn: Binding(
                    get: { model.settings.quickLauncherEnabled },
                    set: { on in
                        do { try model.setQuickLauncherEnabled(on) } catch { status = error.localizedDescription }
                    }))
                Text("Press \(QuickLauncher.hotKeyText) anywhere to pick a bot and send it a message. Meeple only listens for that one key combination, so no Accessibility permission is needed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("When the window is closed") {
                Text("Closing the window keeps Meeple running in the menu bar, so replies and team tasks continue. Quit from the menu bar item or with ⌘Q.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Notify me when a bot finishes or needs approval", isOn: Binding(
                    get: { model.settings.notificationsEnabled },
                    set: { on in Task { notificationProblem = await model.setNotificationsEnabled(on) } }))
                Text(notificationProblem ?? "Only while Meeple isn't in front. Notifications never include message text. An approval notification has Approve and Deny buttons for that one card.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Launch at login", isOn: Binding(
                    get: { loginItem.isOn },
                    set: { loginItem.setEnabled($0) }))
                    .disabled(!loginItem.isAvailable)
                Text(loginItem.message ?? loginItem.explanation)
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let status {
                Text(status).font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: MeepleMetrics.wideSheetWidth)
        .padding(.vertical, 8)
        .onAppear {
            modelName = model.settings.model
            baseURL = model.settings.baseURL
            limits = model.settings.limits
            thinking = model.settings.thinkingLevel
            model.refreshAPIKeyState()
            if model.hasAPIKey && modelList.isEmpty { loadModels() }
            loginItem.refresh()
        }
    }

    private func loadModels() {
        loadingModels = true
        modelListNote = nil
        let url = baseURL
        Task {
            do {
                // Use the info variant so context windows are learned at the same time; compaction needs
                // them and the user shouldn't have to enter anything.
                let info = try await model.availableModelInfo(baseURL: url)
                modelList = info.map(\.id)
                let withWindow = info.filter { $0.contextTokens != nil }.count
                modelListNote = info.isEmpty ? "The API listed no models."
                    : "\(info.count) models · context windows for \(withWindow)"
            } catch {
                modelList = []
                modelListNote = "Couldn't load the list. Type the model name instead."
            }
            loadingModels = false
        }
    }
}
