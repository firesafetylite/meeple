import MeepleCore
import SwiftUI

/// Chat text with Markdown: bold, italic, inline code, links, headings, lists, quotes and code blocks.
public struct MarkdownText: View {
    let source: String
    var size: CGFloat
    var color: Color
    var codeBackground: Color
    var mentions: [String]
    /// Highlight slash commands the same way as @mentions. On for chat text, so `/compact` reads as a command.
    var commands: Bool

    public init(_ source: String, size: CGFloat = 14, color: Color = MeepleTheme.text, codeBackground: Color = Color.black.opacity(0.18),
                mentions: [String] = [], commands: Bool = true) {
        self.mentions = mentions
        self.commands = commands
        self.source = source
        self.size = size
        self.color = color
        self.codeBackground = codeBackground
    }

    enum Block: Equatable {
        case paragraph(String)
        case heading(Int, String)
        case bullet(String, marker: String)
        case quote(String)
        case code(String)
        case rule
    }

    static func parse(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String]?
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
        }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let c = code { blocks.append(.code(c.joined(separator: "\n"))); code = nil } else { flush(); code = [] }
                continue
            }
            if code != nil { code?.append(raw); continue }
            if line.isEmpty { flush(); continue }
            if line.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" }), line.count >= 3 { flush(); blocks.append(.rule); continue }
            // A heading is 1-6 "#" then a space. The old check offset 6 from the start before knowing the
            // line was long enough, so any short line beginning with "#" trapped in String.index and took
            // the whole app down while rendering. Compare the run length instead of indexing.
            let hashes = line.prefix { $0 == "#" }.count
            if hashes >= 1, hashes <= 6, line.dropFirst(hashes).first == " ",
               let h = line.firstIndex(where: { $0 != "#" }) {
                flush(); blocks.append(.heading(hashes, String(line[line.index(after: h)...]))); continue
            }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                flush(); blocks.append(.bullet(String(line.dropFirst(2)), marker: "•")); continue
            }
            // "1. item": the dot must be followed by a space and something after it. Checked by looking at
            // the substring, not by offsetting two characters from the dot, which traps on "1.x".
            if let dot = line.firstIndex(of: "."), dot != line.startIndex, line[..<dot].allSatisfy(\.isNumber),
               line[dot...].hasPrefix(". ") {
                let body = line[line.index(dot, offsetBy: 2)...]
                if !body.isEmpty {
                    flush(); blocks.append(.bullet(String(body), marker: String(line[...dot]))); continue
                }
            }
            if line.hasPrefix("> ") { flush(); blocks.append(.quote(String(line.dropFirst(2)))); continue }
            paragraph.append(raw)
        }
        if let c = code { blocks.append(.code(c.joined(separator: "\n"))) }
        flush()
        return blocks
    }

    public static func inline(_ s: String, mentions: [String] = [], commands: Bool = true, highlight: Color = .clear) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var out = (try? AttributedString(markdown: s, options: options)) ?? AttributedString(s)
        // Longest names first so "Team Leader" wins over "Team".
        for name in Set(mentions).sorted(by: { $0.count > $1.count }) where !name.isEmpty {
            var from = out.startIndex
            while from < out.endIndex, let r = out[from...].range(of: "@" + name, options: .caseInsensitive) {
                let end = r.upperBound
                let after = end == out.endIndex || !(out.characters[end].isLetter || out.characters[end].isNumber)
                let before = r.lowerBound == out.startIndex || { () -> Bool in
                    let c = out.characters[out.characters.index(before: r.lowerBound)]
                    return !(c.isLetter || c.isNumber)
                }()
                if after && before {
                    out[r].inlinePresentationIntent = .stronglyEmphasized
                    out[r].backgroundColor = highlight
                }
                from = end
            }
        }
        // Slash commands get exactly the @mention treatment, so they read as a thing the app understands
        // rather than ordinary text. Only at the start of a line or after a space, so "and/or" doesn't light up.
        if commands {
            var from = out.startIndex
            while from < out.endIndex, let r = out[from...].range(of: "/") {
                let afterSlash = r.upperBound
                guard afterSlash < out.endIndex, out.characters[afterSlash].isLetter else { from = r.upperBound; continue }
                let atStart = r.lowerBound == out.startIndex || {
                    let c = out.characters[out.characters.index(before: r.lowerBound)]
                    return c.isWhitespace || c.isNewline
                }()
                guard atStart else { from = afterSlash; continue }
                // The command word: letters, digits and dashes.
                var end = afterSlash
                while end < out.endIndex, out.characters[end].isLetter || out.characters[end].isNumber || out.characters[end] == "-" {
                    end = out.characters.index(after: end)
                }
                // Without the slash: the name set is keyed on "compact", not "/compact".
                let word = String(out[afterSlash..<end].characters)
                if ChatCommandName.isKnown(word) {
                    out[r.lowerBound..<end].inlinePresentationIntent = .stronglyEmphasized
                    out[r.lowerBound..<end].backgroundColor = highlight
                }
                from = end
            }
        }
        return out
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(Self.parse(source).enumerated()), id: \.offset) { _, block in
                switch block {
                case .paragraph(let t):
                    Text(Self.inline(t, mentions: mentions, commands: commands, highlight: color.opacity(0.2))).font(.system(size: size)).lineSpacing(2)
                case .heading(let level, let t):
                    Text(Self.inline(t, mentions: mentions, commands: commands, highlight: color.opacity(0.2))).font(.system(size: size + CGFloat(max(0, 4 - level)) * 1.5, weight: .semibold))
                case .bullet(let t, let marker):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(marker).font(.system(size: size))
                        Text(Self.inline(t, mentions: mentions, commands: commands, highlight: color.opacity(0.2))).font(.system(size: size)).lineSpacing(2)
                    }
                    .padding(.leading, 4)
                case .quote(let t):
                    HStack(spacing: 8) {
                        Rectangle().fill(color.opacity(0.35)).frame(width: 2)
                        Text(Self.inline(t, mentions: mentions, commands: commands, highlight: color.opacity(0.2))).font(.system(size: size)).opacity(0.8)
                    }
                case .code(let t):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(t).font(.system(size: size - 1.5, design: .monospaced)).fixedSize(horizontal: true, vertical: false)
                            .padding(10)
                    }
                    .background(RoundedRectangle(cornerRadius: MeepleMetrics.controlRadius).fill(codeBackground))
                case .rule:
                    Rectangle().fill(color.opacity(0.25)).frame(height: 1).padding(.vertical, 4)
                }
            }
        }
        .foregroundStyle(color)
        .textSelection(.enabled)
    }
}
