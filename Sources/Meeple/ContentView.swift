import SwiftUI
import MeepleCore

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var ui: UIState

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            if let id = model.selectedBotID, let chat = model.chat(for: id) {
                ChatView(chat: chat)
                    .id(id)
            } else {
                EmptyStateView()
            }
        }
        .sheet(item: $ui.memoryFor) { ref in
            if let bot = model.bot(ref.id), let memory = model.memory(for: ref.id) {
                MemoryView(bot: bot, memory: memory)
            }
        }
        .sheet(item: $ui.teamFeed) { request in
            TeamFeedView(router: model.router, focus: request.focus)
                .environmentObject(model)
        }
        .sheet(isPresented: $ui.connectorsOpen) {
            ConnectorsView(manager: model.connectors)
                .environmentObject(model)
        }
        .sheet(item: $ui.editor) { editor in
            BotEditorSheet(editor: editor)
                .environmentObject(model)
        }
        .alert("Rename Bot", isPresented: Binding(
            get: { ui.renaming != nil },
            set: { if !$0 { ui.renaming = nil } })
        ) {
            TextField("Name", text: $ui.renameText)
            Button("Rename") {
                if let id = ui.renaming {
                    do { try model.renameBot(id: id, to: ui.renameText) }
                    catch { model.errorMessage = error.localizedDescription }
                }
                ui.renaming = nil
            }
            Button("Cancel", role: .cancel) { ui.renaming = nil }
        }
        .confirmationDialog(
            deleteTitle,
            isPresented: Binding(
                get: { ui.confirmingDelete != nil },
                set: { if !$0 { ui.confirmingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Bot, Chat and Memory", role: .destructive) {
                if let id = ui.confirmingDelete {
                    do { try model.deleteBot(id: id) }
                    catch { model.errorMessage = error.localizedDescription }
                }
                ui.confirmingDelete = nil
            }
            Button("Cancel", role: .cancel) { ui.confirmingDelete = nil }
        } message: {
            Text("This removes the bot, its whole chat history, its memory and its files from this Mac. It can't be undone.")
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var deleteTitle: String {
        let name = ui.confirmingDelete.flatMap { model.bot($0)?.name } ?? "this bot"
        return "Delete \(name)?"
    }
}

struct EmptyStateView: View {
    @EnvironmentObject var ui: UIState

    var body: some View {
        VStack(spacing: 14) {
            Text("Meeple")
                .font(.system(size: 34, weight: .bold, design: .rounded))
            Text("Make a bot, give it a job, and start chatting.")
                .foregroundStyle(.secondary)
            Button("New Bot…") { ui.editor = .create }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
