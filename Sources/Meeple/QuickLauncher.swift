import AppKit
import SwiftUI
import Combine
import MeepleCore
import MeepleUI

/// A floating panel that can take typing without bringing the main window forward.
final class QuickLauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { close() }
}

/// Owns the hotkey and the panel. Turned on and off by the Settings toggle.
@MainActor
final class QuickLauncherController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private let openChat: (UUID) -> Void
    private var hotKey: GlobalHotKey?
    private var panel: QuickLauncherPanel?
    private var state: QuickLauncherState?
    private var keyMonitor: Any?
    private var settingsWatch: AnyCancellable?
    private var sizeWatch: AnyCancellable?

    init(model: AppModel, openChat: @escaping (UUID) -> Void) {
        self.model = model
        self.openChat = openChat
        super.init()
        apply(model.settings.quickLauncherEnabled)
        settingsWatch = model.$settings.map(\.quickLauncherEnabled).removeDuplicates()
            .sink { [weak self] on in MainActor.assumeIsolated { self?.apply(on) } }
    }

    private func apply(_ on: Bool) {
        if on, hotKey == nil {
            hotKey = GlobalHotKey { [weak self] in self?.toggle() }
        } else if !on, let key = hotKey {
            key.unregister()
            hotKey = nil
            close()
        }
    }

    func toggle() {
        if let panel, panel.isVisible { close() } else { show() }
    }

    func show() {
        let state = QuickLauncherState(model: model)
        state.onClose = { [weak self] in self?.close() }
        state.onOpenChat = { [weak self] id in
            self?.close()
            self?.openChat(id)
        }
        self.state = state
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let host = NSHostingView(rootView: QuickLauncherView(state: state).environmentObject(model).ignoresSafeArea())
        host.safeAreaRegions = []
        panel.contentView = host
        panel.setContentSize(NSSize(width: 520, height: state.desiredHeight))
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            // The top edge stays put as the panel grows, so it never jumps around.
            panel.setFrameTopLeftPoint(NSPoint(x: f.midX - 260, y: f.minY + f.height * 0.72))
        }
        sizeWatch = state.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.fitHeight() }
        }
        panel.makeKeyAndOrderFront(nil)
        installKeyMonitor()
    }

    /// Resizes to fit what is showing, keeping the top edge where it is.
    private func fitHeight() {
        guard let panel, let state, panel.isVisible else { return }
        let target = state.desiredHeight
        let current = panel.contentRect(forFrameRect: panel.frame).height
        guard abs(target - current) > 1 else { return }
        var frame = panel.frame
        let newFrameHeight = panel.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 520, height: target)).height
        frame.origin.y += frame.height - newFrameHeight
        frame.size.height = newFrameHeight
        panel.setFrame(frame, display: true, animate: false)
    }

    func close() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        sizeWatch = nil
        panel?.orderOut(nil)
        state = nil
    }

    private func makePanel() -> QuickLauncherPanel {
        let p = QuickLauncherPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 120),
                                   styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.delegate = self
        return p
    }

    /// Arrow keys, Escape and ⌘Return / ⌘O while the panel is key. Only this panel's own key events.
    private func installKeyMonitor() {
        if keyMonitor != nil { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, event.window === panel, let state = self.state else { return event }
            let cmd = event.modifierFlags.contains(.command)
            // ⌘V with only a picture on the clipboard attaches it; text pastes as usual.
            if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
               event.charactersIgnoringModifiers == "v", state.stage == .talk, state.chat == nil,
               PictureInput.clipboardIsPictureOnly() {
                PictureInput.fromClipboard().forEach { state.attach($0) }
                return nil
            }
            switch event.keyCode {
            case 53: self.close(); return nil                               // Escape
            case 126 where state.stage == .pick: state.move(-1); return nil // Up
            case 125 where state.stage == .pick: state.move(1); return nil  // Down
            case 36 where cmd, 76 where cmd: state.openFullChat(); return nil // ⌘Return
            case 31 where cmd: state.openFullChat(); return nil             // ⌘O
            default: return event
            }
        }
    }

    nonisolated func windowDidResignKey(_ notification: Notification) {
        MainActor.assumeIsolated {
            // Leave it up while a reply streams or waits for approval, so it isn't lost by a stray click.
            if state?.chat == nil { close() }
        }
    }
}

@MainActor
final class QuickLauncherState: ObservableObject {
    enum Stage { case pick, talk }
    let model: AppModel
    @Published var stage: Stage = .pick
    @Published var query = ""
    @Published var index = 0
    @Published var message = ""
    @Published private(set) var bot: Bot?
    @Published private(set) var chat: ChatViewModel?
    @Published private(set) var sentAt: Int?
    @Published var problem: String?
    var onClose: () -> Void = {}
    var onOpenChat: (UUID) -> Void = { _ in }
    private var watch: AnyCancellable?

    init(model: AppModel) { self.model = model }

    var candidates: [Bot] { model.quickLauncherBots(matching: query) }

    func move(_ step: Int) { index = QuickLauncher.move(index, by: step, count: candidates.count) }

    func pick(_ chosen: Bot? = nil) {
        let list = candidates
        guard let b = chosen ?? (list.indices.contains(index) ? list[index] : nil) else { return }
        bot = b
        stage = .talk
        // Pictures attach to the bot's own chat draft, so watch it for changes.
        if let vm = model.chat(for: b.id) {
            watch = vm.objectWillChange.sink { [weak self] _ in
                DispatchQueue.main.async { self?.objectWillChange.send() }
            }
        }
    }

    var targetChat: ChatViewModel? { bot.flatMap { model.chat(for: $0.id) } }

    var pendingImages: [ImageAttachment] { chat == nil ? (targetChat?.pendingImages ?? []) : [] }

    func attach(_ data: Data) {
        guard let vm = targetChat else { return }
        problem = vm.attachImage(data: data)
    }

    func removePicture(_ id: UUID) { targetChat?.removePendingImage(id) }

    /// The bot's reply as plain text, for copying.
    func copyReply() {
        let text = replyText
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
    }

    @Published var copied = false

    /// How tall the panel should be for what is showing now.
    var desiredHeight: CGFloat {
        let input: CGFloat = 54, footer: CGFloat = 38
        switch stage {
        case .pick:
            let n = candidates.count
            return input + 1 + (n == 0 ? 52 : CGFloat(min(n, 6)) * 34 + 16) + 1 + footer
        case .talk:
            var h = input + 1 + footer
            if !pendingImages.isEmpty { h += 70 }
            if chat != nil || problem != nil { h += (chat == nil ? 40 : 240) }
            return h
        }
    }

    func back() {
        guard chat == nil else { return }
        stage = .pick
        bot = nil
    }

    func send() {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let bot, let vm = model.chat(for: bot.id), !text.isEmpty || !vm.pendingImages.isEmpty else { return }
        if vm.isStreaming { problem = "\(bot.name) is still replying."; return }
        let before = vm.messages.count
        vm.send(text: text)
        guard vm.messages.count > before else {
            problem = vm.lastError ?? "\(bot.name) can't take this right now."
            return
        }
        message = ""
        problem = nil
        copied = false
        sentAt = before
        chat = vm
        watch = vm.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.objectWillChange.send() }
        }
    }

    /// The bot's words after the message sent from here.
    var replyText: String {
        guard let vm = chat, let start = sentAt else { return "" }
        return vm.messages.dropFirst(start)
            .filter { $0.role == .assistant && $0.kind == .text && !$0.content.isEmpty }
            .map(\.content).joined(separator: "\n\n")
    }

    func openFullChat() {
        guard let id = bot?.id ?? (candidates.indices.contains(index) ? candidates[index].id : nil) else { return }
        onOpenChat(id)
    }
}

struct QuickLauncherView: View {
    @ObservedObject var state: QuickLauncherState
    @EnvironmentObject var model: AppModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if let bot = state.bot {
                    BotAvatar(bot: bot, size: 22, awake: state.chat?.isStreaming ?? false)
                    TextField("Message \(bot.name)", text: $state.message)
                        .textFieldStyle(.plain).font(.system(size: 17))
                        .focused($focused)
                        .onSubmit { state.send() }
                    if state.chat == nil { AttachMenu { state.attach($0) } }
                } else {
                    Image(systemName: "magnifyingglass").foregroundStyle(MeepleTheme.muted)
                    TextField("Pick a bot", text: $state.query)
                        .textFieldStyle(.plain).font(.system(size: 17))
                        .focused($focused)
                        .onSubmit { state.pick() }
                        .onChange(of: state.query) { _, _ in state.index = 0 }
                }
            }
            .padding(.horizontal, 16).frame(height: 54)
            if !state.pendingImages.isEmpty, let vm = state.targetChat {
                HStack(spacing: 8) {
                    ForEach(state.pendingImages) { image in
                        PictureThumb(image: image, folder: vm.imagesFolder, side: 52)
                            .overlay(alignment: .topTrailing) {
                                Button { state.removePicture(image.id) } label: {
                                    Image(systemName: "xmark.circle.fill").font(.system(size: 14))
                                        .foregroundStyle(.white, .black.opacity(0.65))
                                }
                                .buttonStyle(.plain).padding(2)
                            }
                    }
                    Spacer()
                }
                .padding(.horizontal, 16).padding(.bottom, 8)
            }
            Hairline()
            if state.stage == .pick {
                pickList.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if state.chat != nil || state.problem != nil {
                replyArea.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if state.stage == .pick || state.chat != nil || state.problem != nil { Hairline() }
            footer
        }
        .background(MeepleTheme.window)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(MeepleTheme.hairline))
        .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
            guard state.stage == .talk, state.chat == nil else { return false }
            return PictureInput.load(from: providers) { state.attach($0) }
        }
        .onAppear { focused = true }
        .onChange(of: state.stage) { _, _ in focused = true }
    }

    private var pickList: some View {
        let list = state.candidates
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 2) {
                    if list.isEmpty {
                        Text(model.isPaused ? "All bots are paused." : (model.bots.isEmpty ? "No bots yet." : "No awake bot matches."))
                            .foregroundStyle(MeepleTheme.muted).padding(14)
                    }
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, bot in
                        Button { state.pick(bot) } label: {
                            HStack(spacing: 10) {
                                BotAvatar(bot: bot, size: 22, awake: nil)
                                Text(bot.name).foregroundStyle(MeepleTheme.text)
                                if !bot.job.isEmpty {
                                    Text(bot.job).foregroundStyle(MeepleTheme.muted).lineLimit(1)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: MeepleMetrics.controlRadius)
                                .fill(i == state.index ? MeepleTheme.selection : .clear))
                            .overlay(alignment: .leading) {
                                if i == state.index {
                                    RoundedRectangle(cornerRadius: 1).fill(MeepleTheme.pastel).frame(width: 2, height: 16)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(bot.id)
                    }
                }
                .padding(8)
            }
            .onChange(of: state.index) { _, i in
                if list.indices.contains(i) { proxy.scrollTo(list[i].id) }
            }
        }
    }

    private var replyArea: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let problem = state.problem {
                    Text(problem).foregroundStyle(MeepleTheme.danger).font(.callout)
                }
                if let vm = state.chat {
                    if vm.isWaitingForApproval {
                        HStack(spacing: 8) {
                            Circle().fill(MeepleTheme.pastel).frame(width: 7, height: 7)
                            Text("Waiting for your approval").foregroundStyle(MeepleTheme.text)
                            Spacer()
                            Button("Open Chat") { state.openFullChat() }
                                .buttonStyle(MeepleButtonStyle(primary: true))
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(MeepleTheme.field))
                    }
                    if let err = vm.lastError, !vm.isStreaming {
                        Text(err).foregroundStyle(MeepleTheme.danger).font(.callout)
                    }
                    let text = state.replyText
                    if text.isEmpty {
                        if vm.isStreaming { ThinkingDots() }
                    } else {
                        MarkdownText(text, color: MeepleTheme.text, codeBackground: MeepleTheme.field)
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if state.stage == .pick {
                hint("↑↓", "move"); hint("Return", "choose")
            } else {
                hint("Return", "send")
                if state.chat == nil { Button("Change bot") { state.back() }.buttonStyle(MeepleQuietButtonStyle()) }
            }
            Spacer()
            if !state.replyText.isEmpty {
                Button(state.copied ? "Copied" : "Copy reply") { state.copyReply() }.buttonStyle(MeepleQuietButtonStyle())
            }
            Button("Open Chat ⌘↩") { state.openFullChat() }.buttonStyle(MeepleQuietButtonStyle())
            hint("Esc", "close")
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 14).frame(height: 38)
    }

    private func hint(_ key: String, _ what: String) -> some View {
        HStack(spacing: 4) {
            Text(key).foregroundStyle(MeepleTheme.text)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).stroke(MeepleTheme.hairline))
            Text(what).foregroundStyle(MeepleTheme.muted)
        }
    }
}
