import Foundation

/// Parses the server-sent-events stream of an OpenAI-compatible chat completions call
/// (`"stream": true`). Each event looks like `data: {...json...}` and the stream ends with
/// `data: [DONE]`. Tool calls arrive in pieces (`delta.tool_calls`) keyed by `index`.
public struct SSEParser: Sendable {
    public enum Event: Equatable, Sendable {
        case delta(String)
        case toolCall(index: Int, id: String?, name: String?, arguments: String?)
        case done
        /// Token counts from the final chunk (`stream_options.include_usage`). `cached` is the prompt
        /// prefix the server reused, which is how you tell prompt caching is working.
        case usage(prompt: Int, cached: Int)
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
            events += try SSEParser.parseLine(line)
        }
        return events
    }

    /// Call when the stream closes, to handle a last line without a trailing newline.
    public mutating func finish() throws -> [Event] {
        defer { buffer = "" }
        guard !buffer.isEmpty else { return [] }
        return try SSEParser.parseLine(buffer)
    }

    /// Parses one line. Returns no events for blank lines, comments, other fields, role-only
    /// deltas and finish markers.
    public static func parseLine(_ rawLine: String) throws -> [Event] {
        var line = rawLine
        if line.hasSuffix("\r") { line.removeLast() }
        guard !line.isEmpty, !line.hasPrefix(":"), line.hasPrefix("data:") else { return [] }
        var payload = line.dropFirst("data:".count)
        if payload.hasPrefix(" ") { payload = payload.dropFirst() }
        let trimmed = payload.trimmingCharacters(in: .whitespaces)
        if trimmed == "[DONE]" { return [.done] }
        let chunk: Chunk
        do {
            chunk = try JSONDecoder().decode(Chunk.self, from: Data(trimmed.utf8))
        } catch {
            throw ProviderError.badResponse("Could not read a streamed chunk.")
        }
        if let message = chunk.error?.message { throw ProviderError.api(message) }
        // Sent once, in a final chunk with no choices.
        if let usage = chunk.usage {
            // DeepSeek: hit + miss is the prompt. OpenAI and xAI: cached is a detail of the prompt.
            if let hit = usage.prompt_cache_hit_tokens {
                let total = hit + (usage.prompt_cache_miss_tokens ?? 0)
                return [.usage(prompt: total, cached: hit)]
            }
            if let prompt = usage.prompt_tokens {
                return [.usage(prompt: prompt, cached: usage.prompt_tokens_details?.cached_tokens ?? 0)]
            }
        }
        var events: [Event] = []
        for choice in chunk.choices ?? [] {
            if let text = choice.delta?.content, !text.isEmpty { events.append(.delta(text)) }
            for (n, call) in (choice.delta?.tool_calls ?? []).enumerated() {
                events.append(.toolCall(index: call.index ?? n, id: call.id,
                                        name: call.function?.name, arguments: call.function?.arguments))
            }
        }
        return events
    }

    private struct Chunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                struct ToolCallDelta: Decodable {
                    struct Function: Decodable { let name: String?; let arguments: String? }
                    let index: Int?
                    let id: String?
                    let function: Function?
                }
                let content: String?
                let tool_calls: [ToolCallDelta]?
            }
            let delta: Delta?
        }
        struct APIError: Decodable { let message: String? }
        struct PromptDetails: Decodable { let cached_tokens: Int? }
        struct Usage: Decodable {
            let prompt_tokens: Int?
            let prompt_tokens_details: PromptDetails?
            /// DeepSeek reports hits on their own fields and has no `cached_tokens`.
            let prompt_cache_hit_tokens: Int?
            let prompt_cache_miss_tokens: Int?
        }
        let choices: [Choice]?
        let error: APIError?
        let usage: Usage?
    }
}
