import Foundation

/// Removes things that look like keys or tokens from short text before it is shown in a
/// notification or saved to the activity log.
public enum ActivityRedactor {
    nonisolated(unsafe) private static let patterns: [NSRegularExpression] = [
        // Well-known key prefixes (xAI, OpenAI, GitHub, Slack, AWS, Google).
        #"\b(?:xai|sk|pk|rk)-[A-Za-z0-9_\-]{8,}"#,
        #"\bgh[pousr]_[A-Za-z0-9]{12,}"#,
        #"\bxox[abprs]-[A-Za-z0-9\-]{8,}"#,
        #"\bAKIA[0-9A-Z]{12,}"#,
        #"\bAIza[0-9A-Za-z_\-]{20,}"#,
        // Bearer tokens and key=value style secrets.
        #"(?i)\bbearer\s+[A-Za-z0-9._\-]{8,}"#,
        #"(?i)\b([A-Za-z_]*(?:api[_-]?key|token|secret|password|passwd)[A-Za-z_]*)\s*[=:]\s*["']?[^\s"']{4,}"#,
        // Long unbroken base64/hex-like runs.
        #"\b[A-Za-z0-9+_\-]{40,}={0,2}"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    public static func redact(_ text: String) -> String {
        var out = text
        for re in patterns {
            let range = NSRange(out.startIndex..., in: out)
            out = re.stringByReplacingMatches(in: out, range: range, withTemplate: "[redacted]")
        }
        return out
    }

    /// Redacts, flattens to one line and cuts to `limit` characters.
    public static func clean(_ text: String, limit: Int) -> String {
        let oneLine = text.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ⏎ ")
        let red = redact(oneLine)
        return red.count > limit ? String(red.prefix(max(0, limit - 1))) + "…" : red
    }
}
