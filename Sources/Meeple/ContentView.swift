import SwiftUI
import AppKit
import MeepleCore
import MeepleUI

/// "system", "light" or "dark" (Appearance in Settings).
enum AppearanceChoice: String, CaseIterable {
    case system, light, dark
    var title: String { rawValue.capitalized }
    var scheme: ColorScheme? { self == .light ? .light : self == .dark ? .dark : nil }
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var ui: UIState
    @AppStorage("meeple.appearance") private var appearance = AppearanceChoice.system.rawValue
    @AppStorage("meeple.teamPanelHidden") private var teamPanelHidden = false
    @State private var pasteMonitorInstalled = false

    /// Below this width the Team Activity panel hides.
    static let teamPanelMinWindowWidth: CGFloat = 1000

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                SidebarView()
                    .frame(width: 232)
                Hairline(vertical: true)
                Group {
                    if let request = ui.teamFeed {
                        TeamFeedView(router: model.router, focus: request.focus)
                            .id(request.id)
                    } else if let gid = model.selectedGroupID, let group = model.groupChat(for: gid) {
                        GroupChatView(chat: group)
                            .id(gid)
                    } else if let id = model.selectedBotID, let chat = model.chat(for: id) {
                        ChatView(chat: chat)
                            .id(id)
                    } else {
                        EmptyStateView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if geo.size.width >= Self.teamPanelMinWindowWidth && !teamPanelHidden {
                    Hairline(vertical: true)
                    TeamActivityPanel(router: model.router)
                        .frame(width: 264)
                }
            }
        }
        .background(MeepleTheme.window)
        .foregroundStyle(MeepleTheme.text)
        .tint(MeepleTheme.accent)
        .ignoresSafeArea(.container, edges: .top)
        .preferredColorScheme(AppearanceChoice(rawValue: appearance)?.scheme)
        .onAppear(perform: installPasteMonitor)
        .sheet(item: $ui.botSettings) { request in
            BotSettingsView(model: model, request: request,
                            onDelete: { ui.confirmingDelete = $0 })
        }
        .sheet(item: $ui.groupEditor) { editor in
            GroupEditorSheet(editor: editor)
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

    /// ⌘V with only a picture on the clipboard attaches it to the open chat; text pastes as usual.
    private func installPasteMonitor() {
        guard !pasteMonitorInstalled else { return }
        pasteMonitorInstalled = true
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [model, ui] event in
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers == "v",
                  !(event.window is QuickLauncherPanel),
                  NSApp.keyWindow?.attachedSheet == nil, ui.teamFeed == nil,
                  PictureInput.clipboardIsPictureOnly() else { return event }
            let pictures = PictureInput.fromClipboard()
            if let gid = model.selectedGroupID, let group = model.groupChat(for: gid) {
                for data in pictures { if let problem = group.attachImage(data: data) { model.errorMessage = problem; break } }
            } else if let id = model.selectedBotID, let chat = model.chat(for: id) {
                for data in pictures { if let problem = chat.attachImage(data: data) { model.errorMessage = problem; break } }
            } else { return event }
            return nil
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
        VStack(spacing: 12) {
            BotAvatar(colorHex: BotPalette.offWhite, icon: MeepleIcon.default.string, size: 52)
            Text("Meeple").font(.system(size: 15, weight: .semibold))
            Text("Make a bot, give it a job, and start chatting.")
                .foregroundStyle(MeepleTheme.muted)
            Button("New Bot…") { ui.editor = .create }
                .buttonStyle(MeepleButtonStyle(primary: true))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
