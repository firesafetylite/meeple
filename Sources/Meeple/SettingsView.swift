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
                Text("Works with any key for the API address below. It is stored in a private file in Meeple's data folder that only your Mac user can read, so macOS never asks for your password.")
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
                Text("Auto thinks more for long or tool-using requests and less for quick chat. Only models that support a reasoning setting use it; others ignore it.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Any OpenAI-compatible API works, for example https://api.openai.com/v1, a local server like http://localhost:11434/v1, or xAI. Meeple adds /chat/completions to the address. Leave the address empty to use xAI.")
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
            Section("When the window is closed") {
                Text("Closing the window keeps Meeple running in the menu bar, so replies and team tasks continue. Quit from the menu bar item or with ⌘Q.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Notify me when a bot finishes or needs approval", isOn: Binding(
                    get: { model.settings.notificationsEnabled },
                    set: { on in Task { notificationProblem = await model.setNotificationsEnabled(on) } }))
                Text(notificationProblem ?? "Only while Meeple isn't in front. Notifications never include message text, and approvals are answered only on the card in Meeple.")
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
        .frame(width: 460)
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
                let ids = try await model.availableModels(baseURL: url)
                modelList = ids
                modelListNote = ids.isEmpty ? "The API listed no models." : "\(ids.count) models"
            } catch {
                modelList = []
                modelListNote = "Couldn't load the list. Type the model name instead."
            }
            loadingModels = false
        }
    }
}
