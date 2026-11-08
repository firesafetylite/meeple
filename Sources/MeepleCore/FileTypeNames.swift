import Foundation

/// A human name for a file type, from its extension.
///
/// `UTType(filenameExtension:)` is Apple-only, and pulling UniformTypeIdentifiers into the core would stop it
/// building on Linux for the sake of a label. The table covers the extensions a chat actually receives; anything
/// else falls back to a generic name rather than guessing.
public enum FileTypeNames {
    private static let names: [String: String] = [
        // Text
        "txt": "Text", "md": "Markdown", "markdown": "Markdown", "rtf": "Rich Text",
        "csv": "CSV", "tsv": "Tab-separated values", "json": "JSON", "xml": "XML", "yaml": "YAML", "yml": "YAML",
        "html": "HTML", "htm": "HTML", "css": "CSS", "log": "Log",
        // Code
        "swift": "Swift source", "rs": "Rust source", "py": "Python source", "js": "JavaScript", "ts": "TypeScript",
        "tsx": "TypeScript", "jsx": "JavaScript", "c": "C source", "h": "C header", "cpp": "C++ source",
        "m": "Objective-C source", "java": "Java source", "go": "Go source", "rb": "Ruby source",
        "sh": "Shell script", "zsh": "Shell script", "toml": "TOML", "ini": "Settings", "cfg": "Settings",
        "sql": "SQL", "patch": "Patch", "diff": "Diff",
        // Documents
        "pdf": "PDF", "doc": "Word document", "docx": "Word document", "pages": "Pages document",
        "xls": "Spreadsheet", "xlsx": "Spreadsheet", "numbers": "Numbers spreadsheet",
        "ppt": "Presentation", "pptx": "Presentation", "key": "Keynote presentation", "epub": "EPUB",
        // Images
        "png": "PNG image", "jpg": "JPEG image", "jpeg": "JPEG image", "gif": "GIF image",
        "heic": "HEIC image", "heif": "HEIF image", "webp": "WebP image", "tiff": "TIFF image",
        "tif": "TIFF image", "bmp": "Bitmap image", "svg": "SVG image", "avif": "AVIF image",
        // Audio and video
        "mp3": "MP3 audio", "m4a": "Audio", "wav": "WAV audio", "flac": "FLAC audio", "aiff": "Audio",
        "mp4": "MP4 video", "mov": "QuickTime video", "mkv": "Matroska video", "webm": "WebM video",
        // Archives
        "zip": "ZIP archive", "tar": "TAR archive", "gz": "Gzip archive", "bz2": "Bzip2 archive",
        "xz": "XZ archive", "7z": "7-Zip archive", "rar": "RAR archive", "dmg": "Disk image",
    ]

    /// The name for `ext` (with or without a leading dot, any case), or nil when it isn't one we know.
    public static func humanName(forExtension ext: String) -> String? {
        let key = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !key.isEmpty else { return nil }
        return names[key]
    }
}
