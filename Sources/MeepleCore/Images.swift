import Foundation
#if canImport(ImageIO)
import ImageIO
import UniformTypeIdentifiers
#endif

/// A picture attached to a message. The file lives next to the chat; `data` is only filled in
/// (from the file) when the picture is sent to the model, and is never saved in the chat file.
public struct ImageAttachment: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var fileName: String
    public var mimeType: String
    public var data: Data?

    public init(id: UUID = UUID(), fileName: String, mimeType: String, data: Data? = nil) {
        self.id = id
        self.fileName = fileName
        self.mimeType = mimeType
        self.data = data
    }

    private enum CodingKeys: String, CodingKey { case id, fileName, mimeType }
}

public enum ImageError: LocalizedError, Equatable {
    case notAnImage, tooBig, tooMany, couldNotSave

    public var errorDescription: String? {
        switch self {
        case .notAnImage: return "That doesn't look like a picture Meeple can read (PNG, JPEG, HEIC, GIF, TIFF or WebP)."
        case .tooBig: return "That picture is too large (over 25 MB)."
        case .tooMany: return "You can attach up to \(ImageStore.maxImagesPerMessage) pictures to one message."
        case .couldNotSave: return "Couldn't save that picture."
        }
    }
}

/// Shrinks a picture for sending. Exists as a protocol because the two platforms differ utterly: macOS decodes
/// any format through ImageIO, while Swift on Linux ships no image codec at all.
public protocol ImageShrinker: Sendable {
    func prepare(_ input: Data) throws -> (data: Data, mimeType: String, ext: String)
}

public enum ImageShrinkers {
    /// The platform's shrinker. Set once at start-up if the default isn't right for the build.
    nonisolated(unsafe) public static var current: ImageShrinker = defaultShrinker

    static var defaultShrinker: ImageShrinker {
        #if canImport(ImageIO)
        return ImageIOShrinker()
        #else
        return PassthroughImageShrinker()
        #endif
    }
}

#if canImport(ImageIO)
/// Decodes and shrinks using the system's image stack.
public struct ImageIOShrinker: ImageShrinker {
    public init() {}
    public func prepare(_ input: Data) throws -> (data: Data, mimeType: String, ext: String) {
        try ImageStore.prepareWithImageIO(input)
    }
}
#else
/// Sends the picture as-is: no decoding, no shrinking, no format check beyond the declared type.
///
/// This keeps chats working on a platform with no image codec instead of refusing pictures outright. The cost
/// is that a large photo goes untruncated, which a caller can avoid by checking `ImageStore.maxInputBytes`.
/// A real Linux shrinker (via the `image` crate behind FFI, or a bundled decoder) plugs in here without any
/// other change.
public struct PassthroughImageShrinker: ImageShrinker {
    public init() {}
    public func prepare(_ input: Data) throws -> (data: Data, mimeType: String, ext: String) {
        if input.isEmpty { throw ImageError.notAnImage }
        return (input, "image/jpeg", "jpg")
    }
}
#endif

/// Reading, shrinking and saving pictures for chats.
public enum ImageStore {
    public static let maxImagesPerMessage = 4
    public static let maxInputBytes = 25_000_000
    /// Longest side after shrinking; large photos and screenshots are sent smaller.
    public static let maxPixel = 1568
    /// Only the newest messages with pictures are sent with their pictures (older ones as a note).
    public static let resendLimit = 3

    /// Decodes a picture, shrinks it, and re-encodes it as JPEG (PNG if it has transparency).
    ///
    /// Delegates: macOS has ImageIO, Linux has no image codec in the standard library, so the shrinker is a
    /// per-platform choice rather than a hard dependency. See `ImageShrinkers`.
    public static func prepare(_ input: Data) throws -> (data: Data, mimeType: String, ext: String) {
        guard input.count <= maxInputBytes else { throw ImageError.tooBig }
        return try ImageShrinkers.current.prepare(input)
    }

    /// The macOS implementation: decodes any format the system reads.
    #if canImport(ImageIO)
    static func prepareWithImageIO(_ input: Data) throws -> (data: Data, mimeType: String, ext: String) {
        guard let source = CGImageSourceCreateWithData(input as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let type = CGImageSourceGetType(source), UTType(type as String)?.conforms(to: .image) == true else {
            throw ImageError.notAnImage
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let w = (props?[kCGImagePropertyPixelWidth] as? Int) ?? maxPixel
        let h = (props?[kCGImagePropertyPixelHeight] as? Int) ?? maxPixel
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixel, max(w, h, 1)),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw ImageError.notAnImage }
        let hasAlpha: Bool
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: hasAlpha = false
        default: hasAlpha = (props?[kCGImagePropertyHasAlpha] as? Bool) ?? true
        }
        let png = hasAlpha
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, (png ? UTType.png : UTType.jpeg).identifier as CFString, 1, nil) else {
            throw ImageError.couldNotSave
        }
        CGImageDestinationAddImage(dest, image, png ? nil : [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ImageError.couldNotSave }
        return (out as Data, png ? "image/png" : "image/jpeg", png ? "png" : "jpg")
    }
    #endif

    /// Shrinks and saves a picture in `folder`, returning the attachment (without its data).
    public static func save(_ input: Data, in folder: URL) throws -> ImageAttachment {
        let prepared = try prepare(input)
        let id = UUID()
        let name = "\(id.uuidString).\(prepared.ext)"
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try prepared.data.write(to: folder.appendingPathComponent(name), options: .atomic)
        } catch {
            throw ImageError.couldNotSave
        }
        return ImageAttachment(id: id, fileName: name, mimeType: prepared.mimeType)
    }

    public static func url(for image: ImageAttachment, in folder: URL) -> URL {
        // A file name from a chat file is never allowed to point outside the folder.
        folder.appendingPathComponent((image.fileName as NSString).lastPathComponent)
    }

    public static func delete(_ image: ImageAttachment, in folder: URL) {
        try? FileManager.default.removeItem(at: url(for: image, in: folder))
    }

    /// The attachment with its picture read from the file (nil data if the file is gone).
    public static func loaded(_ image: ImageAttachment, in folder: URL) -> ImageAttachment {
        var copy = image
        copy.data = try? Data(contentsOf: url(for: image, in: folder))
        return copy
    }

    /// Prepares the pictures of a conversation for sending: the newest `resendLimit` messages that have
    /// pictures keep them (loaded from files); older ones are replaced by a short note in the text.
    public static func forSending(_ messages: [ChatMessage], folder: URL) -> [ChatMessage] {
        let withImages = messages.indices.filter { !(messages[$0].images ?? []).isEmpty }
        let keep = Set(withImages.suffix(resendLimit))
        var out = messages
        for i in withImages {
            guard let images = messages[i].images else { continue }
            if keep.contains(i) {
                out[i].images = images.map { loaded($0, in: folder) }.filter { $0.data != nil }
            } else {
                out[i].images = nil
                let note = "[\(images.count) picture\(images.count == 1 ? " was" : "s were") attached here and aren't sent again.]"
                out[i].content = out[i].content.isEmpty ? note : out[i].content + "\n" + note
            }
        }
        return out
    }
}
