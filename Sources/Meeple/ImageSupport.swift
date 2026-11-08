import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MeepleCore
import MeepleUI

/// Reading pictures from the clipboard, a file chooser and drops.
enum PictureInput {
    static let imageTypes: [UTType] = [.png, .jpeg, .heic, .gif, .tiff, .webP, .bmp]

    /// Pictures on the clipboard: copied image files from Finder, or image data (screenshots, copied images).
    static func fromClipboard(_ pb: NSPasteboard = .general) -> [Data] {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            let pictures = urls.filter { url in
                (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)?.conforms(to: .image) == true
            }.compactMap { try? Data(contentsOf: $0) }
            if !pictures.isEmpty { return pictures }
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pb.data(forType: type) { return [data] }
        }
        return []
    }

    /// True when Cmd-V should attach a picture instead of pasting text.
    static func clipboardIsPictureOnly(_ pb: NSPasteboard = .general) -> Bool {
        if pb.string(forType: .string)?.isEmpty == false { return false }
        return !fromClipboard(pb).isEmpty
    }

    @MainActor
    static func choose() -> [Data] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose pictures to attach"
        guard panel.runModal() == .OK else { return [] }
        return panel.urls.compactMap { try? Data(contentsOf: $0) }
    }

    /// Loads pictures from dropped items (files or raw image data).
    static func load(from providers: [NSItemProvider], into handle: @escaping @MainActor (Data) -> Void) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)?.conforms(to: .image) == true,
                          let data = try? Data(contentsOf: url) else { return }
                    Task { @MainActor in handle(data) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                accepted = true
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in handle(data) }
                }
            }
        }
        return accepted
    }
}

/// The paperclip button: choose pictures, or paste one from the clipboard.
struct AttachMenu: View {
    let attach: (Data) -> Void

    var body: some View {
        Menu {
            Button("Choose Pictures…") { PictureInput.choose().forEach(attach) }
            Button("Paste Picture from Clipboard") { PictureInput.fromClipboard().forEach(attach) }
                .disabled(PictureInput.fromClipboard().isEmpty)
        } label: {
            Image(systemName: "paperclip").font(.system(size: MeepleFont.field, weight: .medium)).foregroundStyle(MeepleTheme.muted)
                .frame(width: 22, height: 26)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Attach pictures (or press ⌘V to paste one)")
    }
}

/// A picture from a chat's folder, shown as a rounded thumbnail.
struct PictureThumb: View {
    let image: ImageAttachment
    let folder: URL
    var side: CGFloat = 56
    var fill = true

    var body: some View {
        let url = ImageStore.url(for: image, in: folder)
        Group {
            if let ns = NSImage(contentsOf: url) {
                if fill {
                    Image(nsImage: ns).resizable().scaledToFill().frame(width: side, height: side).clipped()
                } else {
                    Image(nsImage: ns).resizable().scaledToFit().frame(maxWidth: side, maxHeight: side)
                }
            } else {
                Image(systemName: "photo").foregroundStyle(MeepleTheme.muted).frame(width: side, height: side)
            }
        }
        .background(MeepleTheme.field)
        .clipShape(RoundedRectangle(cornerRadius: MeepleMetrics.rowRadius))
        .contentShape(Rectangle())
        .onTapGesture { NSWorkspace.shared.open(url) }
        .help("Open in Preview")
    }
}

/// Pictures waiting to be sent, with a small remove button on each.
struct PendingPicturesStrip: View {
    let images: [ImageAttachment]
    let folder: URL
    let remove: (UUID) -> Void

    var body: some View {
        if !images.isEmpty {
            HStack(spacing: 8) {
                ForEach(images) { image in
                    PictureThumb(image: image, folder: folder)
                        .overlay(alignment: .topTrailing) {
                            Button { remove(image.id) } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: MeepleFont.title))
                                    .foregroundStyle(.white, .black.opacity(0.65))
                            }
                            .buttonStyle(.plain)
                            .padding(3)
                            .help("Remove")
                        }
                }
                Spacer()
            }
            .modifier(ChatColumn())
            .padding(.top, 6)
        }
    }
}

/// Pictures inside a message bubble.
struct MessagePictures: View {
    let images: [ImageAttachment]
    let folder: URL

    var body: some View {
        if !images.isEmpty {
            HStack(spacing: 6) {
                ForEach(images) { image in
                    PictureThumb(image: image, folder: folder, side: images.count == 1 ? 240 : 110, fill: images.count > 1)
                }
            }
        }
    }
}

/// A sent or forwarded file: an icon badge, the name, its size and type, a preview for text, and the
/// actions. Clicking the card opens the file, so the buttons are a shortcut rather than the only way in.
struct FileCard: View {
    let file: FileAttachment
    let folder: URL

    private var url: URL { Attachments.url(for: file, in: folder) }
    private var sizeAndType: String {
        file.byteCount > 0 ? "\(file.sizeText) · \(file.typeName)" : file.typeName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let preview = file.preview?.trimmingCharacters(in: .whitespacesAndNewlines), !preview.isEmpty {
                previewBox(preview)
            }
            actions
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: cardWidth, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: MeepleMetrics.cardRadius).fill(MeepleTheme.field))
        .overlay(RoundedRectangle(cornerRadius: MeepleMetrics.cardRadius).strokeBorder(MeepleTheme.hairline))
        .contentShape(RoundedRectangle(cornerRadius: MeepleMetrics.cardRadius))
        .onTapGesture { NSWorkspace.shared.open(url) }
        .help(file.displayName)
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(url) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Divider()
            Button("Save As…") { saveAs() }
        }
    }

    /// Wide enough for a long name without it turning into a banner; text previews get more room.
    private var cardWidth: CGFloat { file.isText ? 380 : 320 }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            fileIcon
            VStack(alignment: .leading, spacing: 2) {
                // Two lines: a long archive name keeps its extension instead of losing it to the ellipsis.
                Text(file.displayName)
                    .font(.system(size: MeepleFont.field, weight: .semibold))
                    .foregroundStyle(MeepleTheme.text)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                Text(sizeAndType)
                    .font(.system(size: MeepleFont.caption))
                    .foregroundStyle(MeepleTheme.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    /// The Finder icon is a whole glyph at 30pt next to 13pt text; a tinted badge with the extension on it
    /// reads better and matches the square tiles used for pictures.
    private var fileIcon: some View {
        let ext = (file.displayName as NSString).pathExtension.uppercased()
        return RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(MeepleTheme.text.opacity(0.07))
            .frame(width: 34, height: 34)
            .overlay {
                VStack(spacing: 0) {
                    Image(systemName: symbol)
                        .font(.system(size: MeepleFont.field, weight: .medium))
                        .foregroundStyle(MeepleTheme.text.opacity(0.75))
                    if !ext.isEmpty, ext.count <= 5 {
                        Text(ext)
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(MeepleTheme.muted)
                    }
                }
            }
    }

    private var symbol: String {
        if file.isText { return "doc.plaintext" }
        let t = file.typeName.lowercased()
        if t.contains("image") { return "photo" }
        if t.contains("archive") || t.contains("zip") { return "doc.zipper" }
        if t.contains("audio") { return "waveform" }
        if t.contains("video") { return "film" }
        if t.contains("pdf") { return "doc.richtext" }
        return "doc"
    }

    private func previewBox(_ preview: String) -> some View {
        Text(preview)
            .font(.system(size: MeepleFont.caption, design: .monospaced))
            .foregroundStyle(MeepleTheme.muted)
            .lineLimit(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: MeepleMetrics.controlRadius).fill(MeepleTheme.window.opacity(0.55)))
    }

    /// Right-aligned and compact: three full-width link words competed with the file name above them.
    private var actions: some View {
        HStack(spacing: 6) {
            action("Open", symbol: "arrow.up.forward.app", prominent: true) { NSWorkspace.shared.open(url) }
            action("Reveal", symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            action("Save As…", symbol: "square.and.arrow.down") { saveAs() }
        }
    }

    private func action(_ title: String, symbol: String, prominent: Bool = false, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: symbol)
                .font(.system(size: MeepleFont.caption, weight: .medium))
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(prominent ? MeepleTheme.text.opacity(0.10) : MeepleTheme.text.opacity(0.05))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(prominent ? MeepleTheme.text : MeepleTheme.muted)
        .help(title)
    }

    private func saveAs() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.displayName
        guard panel.runModal() == .OK, let target = panel.url else { return }
        try? FileManager.default.removeItem(at: target)
        try? FileManager.default.copyItem(at: url, to: target)
    }
}

/// "Forwarded from …", with the quote and link it carries.
struct ForwardedLabel: View {
    let info: ForwardInfo
    var color: Color = MeepleTheme.muted

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Forwarded from \(info.fromName)", systemImage: "arrowshape.turn.up.right")
                .font(.system(size: MeepleFont.caption, weight: .medium))
                .foregroundStyle(color)
            if let quote = info.quote {
                VStack(alignment: .leading, spacing: 2) {
                    if let author = info.quoteAuthor {
                        Text(author).font(.system(size: MeepleFont.caption, weight: .semibold)).foregroundStyle(color)
                    }
                    Text(quote).font(.system(size: MeepleFont.field)).foregroundStyle(MeepleTheme.text).lineLimit(12).textSelection(.enabled)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: MeepleMetrics.cardRadius).fill(MeepleTheme.bubble))
                .overlay(alignment: .leading) { Rectangle().fill(MeepleTheme.hairline).frame(width: 3) }
            }
            if let link = info.link, let url = URL(string: link) {
                Link(destination: url) {
                    Label(link, systemImage: "link").font(.system(size: MeepleFont.small)).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }
}

/// Everything a message carries besides its words: forwarded label, pictures (click to enlarge) and file cards.
struct MessageAttachments: View {
    var forwarded: ForwardInfo?
    var images: [ImageAttachment]?
    var files: [FileAttachment]?
    let folder: URL?
    var alignment: HorizontalAlignment = .leading

    var body: some View {
        if forwarded != nil || !(images ?? []).isEmpty || !(files ?? []).isEmpty {
            VStack(alignment: alignment, spacing: 6) {
                if let forwarded { ForwardedLabel(info: forwarded) }
                if let images, let folder { MessagePictures(images: images, folder: folder) }
                if let files, let folder {
                    ForEach(files) { FileCard(file: $0, folder: folder) }
                }
            }
        }
    }
}

/// Draws an SVG into PNG bytes for `send_attachment` / `forward_message` (the core can't use AppKit).
enum SVGRasterizer {
    static func png(_ data: Data, maxPixel: Int) -> Data? {
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(2.0, Double(maxPixel) / Double(max(image.size.width, image.size.height)))
        let w = max(1, Int(image.size.width * scale)), h = max(1, Int(image.size.height * scale))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
