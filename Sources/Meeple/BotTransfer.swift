import AppKit
import UniformTypeIdentifiers
import MeepleCore

/// Bots ▸ Export Bot…, Export All…, Import…. Files are plain JSON with a `.meeple` extension.
/// Only bots, memory notes and (if checked) chat text go in. Keys, tokens, settings,
/// workspace files, routines and the activity log never do (see BotExport in MeepleCore).
@MainActor
enum BotTransfer {
    private static var contentTypes: [UTType] { [UTType(filenameExtension: "meeple") ?? .json, .json] }

    static func exportBots(model: AppModel, ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let names = ids.compactMap { model.bot($0)?.name }
        let panel = NSSavePanel()
        panel.title = ids.count == 1 ? "Export Bot" : "Export All Bots"
        panel.prompt = "Export"
        panel.allowedContentTypes = [UTType(filenameExtension: "meeple") ?? .json]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let base = ids.count == 1 ? (names.first ?? "Bot") : "Meeple Bots"
        panel.nameFieldStringValue = safeFileName(base) + ".meeple"

        let accessory = ExportAccessory()
        panel.accessoryView = accessory.view

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try model.exportBots(ids: ids, includeHistory: accessory.includeHistory)
            try data.write(to: url, options: .atomic)
            // Private to this user: chat text can hold anything that was typed.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            alert("Couldn't export", error.localizedDescription, style: .warning)
        }
    }

    static func importBots(model: AppModel, select: (UUID) -> Void) {
        let panel = NSOpenPanel()
        panel.title = "Import Bots"
        panel.prompt = "Import"
        panel.allowedContentTypes = contentTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > BotExport.maxFileBytes { throw BotImportError.tooLarge }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let made = try model.importBots(from: data)
            if let first = made.first { select(first.id) }
            let list = made.map(\.name).joined(separator: ", ")
            alert(made.count == 1 ? "Imported 1 bot" : "Imported \(made.count) bots",
                  "Added as new bots: \(list). Nothing existing was changed.", style: .informational)
        } catch let error as BotImportError {
            alert("Couldn't import this file", error.localizedDescription, style: .warning)
        } catch {
            alert("Couldn't import this file", "It couldn't be read. \(error.localizedDescription)", style: .warning)
        }
    }

    private static func safeFileName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        let cleaned = s.components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Bot" : String(cleaned.prefix(60))
    }

    private static func alert(_ title: String, _ text: String, style: NSAlert.Style) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.alertStyle = style
        a.addButton(withTitle: "OK")
        a.runModal()
    }
}

/// The save panel's extra controls: the history checkbox (off) and the privacy note.
@MainActor
private final class ExportAccessory {
    let view: NSView
    private let box: NSButton

    var includeHistory: Bool { box.state == .on }

    init() {
        box = NSButton(checkboxWithTitle: "Include chat history", target: nil, action: nil)
        box.state = .off
        let note = NSTextField(wrappingLabelWithString:
            "Chat text can contain anything you typed; keep exported files private. API keys, tokens, settings, workspace files, routines and the activity log are never exported.")
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 380
        let stack = NSStackView(views: [box, note])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 90))
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            note.widthAnchor.constraint(equalToConstant: 380),
        ])
        view = container
    }
}
