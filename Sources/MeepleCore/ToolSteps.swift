import Foundation

/// Plain one-line wording for tool calls and results, shared by the chat rows.
public enum ToolSummary {
    public static func friendly(_ tool: String?) -> String {
        (tool ?? "tool").replacingOccurrences(of: "_", with: " ")
    }

    /// What a tool call is about, from its arguments.
    public static func preview(tool: String, arguments: String) -> String {
        let args = (try? JSONValue.parse(arguments)) ?? .object([:])
        func clip(_ s: String, _ n: Int = 160) -> String { s.count > n ? String(s.prefix(n)) + "…" : s }
        switch tool {
        case "run_command": return clip(args["command"]?.stringValue ?? "Run a command")
        case "write_file": return "Write \(args["path"]?.stringValue ?? "a file")"
        case "write_note_file": return "Write note \(args["filename"]?.stringValue ?? "")".trimmingCharacters(in: .whitespaces)
        case "read_file": return "Read \(args["path"]?.stringValue ?? "a file")"
        case "list_files":
            let p = args["path"]?.stringValue ?? ""
            return p.isEmpty ? "List files" : "List files in \(p)"
        case "web_search": return "Searched the web: " + clip(args["query"]?.stringValue ?? "", 100)
        case "web_fetch": return "Opened " + clip(shortURL(args["url"]?.stringValue ?? "a web page"), 100)
        case "remember": return "Remember: " + clip(args["note"]?.stringValue ?? args["text"]?.stringValue ?? "", 80)
        case "forward_message": return "Forward to \(args["to"]?.stringValue ?? "a chat")"
        case "send_attachment":
            let paths = [args["path"]?.stringValue].compactMap { $0 } + (args["paths"].flatMap { v -> [String]? in
                if case .array(let a) = v { return a.compactMap(\.stringValue) } else { return nil } } ?? [])
            let what = paths.isEmpty ? "a file" : clip(paths.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "), 80)
            if let g = args["group"]?.stringValue, !g.isEmpty { return "Send \(what) to \(g)" }
            return "Send \(what)"
        default: return friendly(tool).prefix(1).uppercased() + friendly(tool).dropFirst()
        }
    }

    /// "https://www.apple.com/apple-homeview/" → "apple.com/apple-homeview".
    public static func shortURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["https://", "http://"] where s.lowercased().hasPrefix(p) { s.removeFirst(p.count) }
        if s.lowercased().hasPrefix("www.") { s.removeFirst(4) }
        while s.hasSuffix("/") { s.removeLast() }
        return s.isEmpty ? raw : s
    }

    /// One short line for a tool's result.
    public static func line(tool: String?, result: String) -> String {
        let text = result.trimmingCharacters(in: .whitespacesAndNewlines)
        switch tool {
        case "post_to_group":
            if text.hasPrefix("Posted"), let q1 = text.firstIndex(of: "\""),
               let q2 = text[text.index(after: q1)...].firstIndex(of: "\"") {
                let group = String(text[text.index(after: q1)..<q2])
                if let r = text.range(of: "asked "), let end = text.range(of: " to answer") {
                    return "Posted in \(group) and asked \(text[r.upperBound..<end.lowerBound]) to reply there"
                }
                return "Posted in \(group)"
            }
            if text.hasPrefix("Not posted: ") { return "Couldn't post: " + text.dropFirst("Not posted: ".count) }
        case "forward_message", "send_attachment":
            if text.hasPrefix("Forwarded") || text.hasPrefix("Sent") {
                return String(text.split(separator: ".", maxSplits: 1).first ?? Substring(text))
            }
        case "set_thinking":
            if let r = text.range(of: "Thinking set to "), let end = text[r.upperBound...].firstIndex(where: { !$0.isLetter }) {
                return "Thinking set to \(text[r.upperBound..<end]) for this reply"
            }
        default: break
        }
        let name = friendly(tool)
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return first.isEmpty ? name : "\(name): \(first)"
    }
}

/// One tool call from start to finish: the call, the user's answer if it needed one, and the result.
public struct ToolStep: Identifiable, Equatable {
    public var id: String
    public var toolName: String
    public var label: String
    public var approval: ApprovalStatus?
    public var result: String?

    public var isRunning: Bool { result == nil && (approval == nil || approval == .approved) }
    public var failed: Bool {
        if let a = approval, a == .denied || a == .expired { return true }
        guard let r = result else { return false }
        return r.hasPrefix("Error") || r.hasPrefix("Not run") || r.hasPrefix("Not posted") || r.hasPrefix("Not forwarded")
            || r.hasPrefix("Not sent") || r.hasPrefix("SEARCH FAILED")
    }

    /// The single line shown for this step.
    public var line: String {
        if ["post_to_group", "set_thinking", "forward_message", "send_attachment"].contains(toolName), let r = result, !failed {
            return ToolSummary.line(tool: toolName, result: r)
        }
        if let a = approval, a == .denied || a == .expired { return label + "  →  " + (a == .denied ? "denied" : "expired") }
        guard let r = result else { return label + " …" }
        let first = r.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        var short = first.count > 70 ? String(first.prefix(70)) + "…" : first
        if short.hasSuffix(".") { short.removeLast() }
        return short.isEmpty ? label : label + "  →  " + short
    }

    /// A tool-call-only reply, an approval card, or a tool result (not `message_bot`, which has its own rows).
    public static func isStepMessage(_ m: ChatMessage) -> Bool {
        if m.kind == .approval { return true }
        if m.role == .tool { return m.toolName != "message_bot" }
        guard m.role == .assistant, m.kind == .text, m.content.isEmpty, !m.isError, let calls = m.toolCalls else { return false }
        return calls.contains { $0.name != "message_bot" }
    }

    /// Folds a run of step messages into one step per call.
    public static func build(from messages: [ChatMessage]) -> [ToolStep] {
        var steps: [ToolStep] = []
        func index(_ callID: String?) -> Int? { callID.flatMap { id in steps.firstIndex { $0.id == id } } }
        for m in messages {
            if m.kind == .approval, let a = m.approval {
                if let i = index(a.toolCallID) {
                    steps[i].approval = a.status
                } else {
                    steps.append(ToolStep(id: a.toolCallID, toolName: a.toolName,
                                          label: ToolSummary.preview(tool: a.toolName, arguments: a.arguments), approval: a.status))
                }
                if let i = index(a.toolCallID), steps[i].label == ToolSummary.friendly(steps[i].toolName).capitalizedFirst {
                    steps[i].label = ToolSummary.preview(tool: a.toolName, arguments: a.arguments)
                }
            } else if m.role == .tool {
                if let i = index(m.toolCallID) {
                    steps[i].result = m.content
                } else {
                    steps.append(ToolStep(id: m.toolCallID ?? m.id.uuidString, toolName: m.toolName ?? "tool",
                                          label: ToolSummary.preview(tool: m.toolName ?? "tool", arguments: "{}"), result: m.content))
                }
            } else if let calls = m.toolCalls {
                for c in calls where c.name != "message_bot" && index(c.id) == nil {
                    steps.append(ToolStep(id: c.id, toolName: c.name, label: ToolSummary.preview(tool: c.name, arguments: c.arguments)))
                }
            }
        }
        return steps
    }
}

/// Settings > Chat > "Show tool calls". Display only: the Activity Log records every call either way.
public enum ToolCallDisplay: String, Codable, CaseIterable, Sendable {
    /// Every step, as before.
    case show
    /// No routine tool rows. Approvals, failed steps and notices still show.
    case hidden

    public var title: String {
        switch self {
        case .show: return "Show"
        case .hidden: return "Hidden"
        }
    }

    /// "Collapsed" was a third option that only drew one line and couldn't be opened; it sat between the two
    /// useful choices without adding one. A saved setting of "collapsed" now reads as "show", which is the
    /// closest of the two remaining behaviours (the steps are still there, and still openable).
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ToolCallDisplay(rawValue: raw) ?? .show
    }
}

/// What a chat draws for its tool activity under each `ToolCallDisplay` choice.
public enum ToolRows {
    /// The steps to draw for one run, and whether the row may open to them. nil draws nothing.
    /// Hidden still keeps failed steps (denied, expired, errors) so nothing that needs attention disappears.
    public static func visible(_ steps: [ToolStep], display: ToolCallDisplay) -> (steps: [ToolStep], expandable: Bool)? {
        guard !steps.isEmpty else { return nil }
        switch display {
        case .show: return (steps, true)
        case .hidden:
            let failed = steps.filter(\.failed)
            return failed.isEmpty ? nil : (failed, true)
        }
    }

    /// Folds runs of tool calls, approvals and results into one group item each, applying `display`.
    /// An approval still waiting for an answer always stays on its own, whatever the setting.
    public static func group<Item>(_ items: [Item], message: (Item) -> ChatMessage?, pending: Set<UUID>,
                                   display: ToolCallDisplay,
                                   makeGroup: (_ id: UUID, _ steps: [ToolStep], _ expandable: Bool) -> Item) -> [Item] {
        var out: [Item] = []
        var run: [ChatMessage] = []
        func flush() {
            guard let first = run.first else { return }
            if let shown = visible(ToolStep.build(from: run), display: display) {
                out.append(makeGroup(first.id, shown.steps, shown.expandable))
            }
            run = []
        }
        for item in items {
            guard let m = message(item), ToolStep.isStepMessage(m) else {
                flush(); out.append(item); continue
            }
            if m.kind == .approval, pending.contains(m.id) {
                // The call message just before it is what the card already describes.
                if let id = m.approval?.toolCallID, let last = run.last, last.role == .assistant,
                   last.toolCalls?.contains(where: { $0.id == id }) == true { run.removeLast() }
                flush(); out.append(item)
            } else {
                run.append(m)
            }
        }
        flush()
        return out
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
