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
            Image(systemName: "paperclip").font(.system(size: 13, weight: .medium)).foregroundStyle(MeepleTheme.muted)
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
        .clipShape(RoundedRectangle(cornerRadius: 10))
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
                                    .font(.system(size: 15))
                                    .foregroundStyle(.white, .black.opacity(0.65))
                            }
                            .buttonStyle(.plain)
                            .padding(3)
                            .help("Remove")
                        }
                }
                Spacer()
            }
            .frame(maxWidth: ChatLayout.columnWidth)
            .padding(.horizontal, 24)
            .padding(.top, 6)
            .frame(maxWidth: .infinity)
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
