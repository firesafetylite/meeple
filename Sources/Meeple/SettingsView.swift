import SwiftUI
import MeepleCore

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var keyField = ""
    @State private var modelName = ""
    @State private var baseURL = ""
    @State private var status: String?

    var body: some View {
        Form {
            Section("xAI API key") {
                SecureField("API key", text: $keyField, prompt: Text(model.hasAPIKey ? "Saved in Keychain" : "Paste your key"))
                HStack {
                    Button("Save Key") {
                        do {
                            try model.setAPIKey(keyField)
                            keyField = ""
                            status = "Key saved to your Keychain."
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
                Text("The key is stored only in the macOS Keychain, never in a file.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Model") {
                TextField("Model", text: $modelName)
                TextField("Server address", text: $baseURL)
                Button("Save") {
                    do { try model.updateSettings(model: modelName, baseURL: baseURL); status = "Settings saved." }
                    catch { status = error.localizedDescription }
                }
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
            model.refreshAPIKeyState()
        }
    }
}
