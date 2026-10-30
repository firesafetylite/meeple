import Foundation

/// Parses the server-sent-events stream of an OpenAI-compatible chat completions call
/// (`"stream": true`). Each event looks like `data: {...json...}` and the stream ends with
/// `data: [DONE]`.
public struct SSEParser: Sendable {
    public enum Event: Equatable, Sendable {
        case delta(String)
        case done
    }

    private var buffer = ""

    public init() {}

    /// Feed raw text as it arrives (it may be cut mid-line). Returns events for complete lines.
    public mutating func feed(_ text: String) throws -> [Event] {
        buffer += text
        var events: [Event] = []
        while let range = buffer.range(of: "\n") {
            let line = String(buffer[buffer.startIndex..<range.lowerBound])
            buffer.removeSubrange(buffer.startIndex..<range.upperBound)
            if let event = try SSEParser.parseLine(line) { events.append(event) }
        }
        return events
    }

    /// Call when the stream closes, to handle a last line without a trailing newline.
    public mutating func finish() throws -> [Event] {
        defer { buffer = "" }
        guard !buffer.isEmpty, let event = try SSEParser.parseLine(buffer) else { return [] }
        return [event]
    }

    /// Parses one line. Returns nil for lines that carry no text (blank, comments, other fields,
    /// role-only deltas, finish markers).
    public static func parseLine(_ rawLine: String) throws -> Event? {
        var line = rawLine
        if line.hasSuffix("\r") { line.removeLast() }
        guard !line.isEmpty, !line.hasPrefix(":"), line.hasPrefix("data:") else { return nil }
        var payload = line.dropFirst("data:".count)
        if payload.hasPrefix(" ") { payload = payload.dropFirst() }
        let trimmed = payload.trimmingCharacters(in: .whitespaces)
        if trimmed == "[DONE]" { return .done }
        guard let data = trimmed.data(using: .utf8) else { return nil }
        let chunk: Chunk
        do {
            chunk = try JSONDecoder().decode(Chunk.self, from: data)
        } catch {
            throw ProviderError.badResponse("Could not read a streamed chunk.")
        }
        if let message = chunk.error?.message { throw ProviderError.api(message) }
        let text = chunk.choices?.compactMap { $0.delta?.content }.joined() ?? ""
        return text.isEmpty ? nil : .delta(text)
    }

    private struct Chunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable { let content: String? }
            let delta: Delta?
        }
        struct APIError: Decodable { let message: String? }
        let choices: [Choice]?
        let error: APIError?
    }
}
