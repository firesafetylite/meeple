import Foundation

// MARK: HTTP client (injectable so tests never touch the network)

/// One HTTP GET answer. Redirects are NOT followed by the client; `WebFetcher` follows them
/// itself so every hop goes through the safety check.
public struct HTTPResponse: Sendable, Equatable {
    public var status: Int
    public var url: URL
    /// Header names lowercased.
    public var headers: [String: String]
    public var body: Data
    /// True when the body was cut at the size cap.
    public var truncated: Bool

    public init(status: Int, url: URL, headers: [String: String] = [:], body: Data = Data(), truncated: Bool = false) {
        self.status = status
        self.url = url
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { _, b in b })
        self.body = body
        self.truncated = truncated
    }

    public var contentType: String {
        (headers["content-type"] ?? "").split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
    }
}

public protocol HTTPClient: Sendable {
    /// A plain GET. Must not follow redirects, send cookies or credentials. Stops reading at `maxBytes`.
    func get(_ url: URL, headers: [String: String], timeout: TimeInterval, maxBytes: Int) async throws -> HTTPResponse
}

public enum WebError: LocalizedError, Equatable {
    case badURL(String)
    case unsafe(String)
    case tooManyRedirects
    case timedOut(Int)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .badURL(let s): return "That isn't a usable web address (\(s)). Give a full http or https URL."
        case .unsafe(let s): return "Blocked for safety: \(s). web_fetch only opens public http/https sites."
        case .tooManyRedirects: return "The site redirected too many times."
        case .timedOut(let s): return "The site didn't answer within \(s) seconds."
        case .network(let s): return "Couldn't reach the site: \(s)"
        }
    }
}

/// The live client: an ephemeral URLSession with no cookies, no cache, no saved credentials,
/// and redirects handed back to the caller instead of followed.
public final class URLSessionHTTPClient: HTTPClient, @unchecked Sendable {
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
                completionHandler(.performDefaultHandling, nil)
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)   // never send credentials
            }
        }
    }

    public static let shared = URLSessionHTTPClient()
    private let session: URLSession
    private let delegate = NoRedirects()

    public init() {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieAcceptPolicy = .never
        c.httpShouldSetCookies = false
        c.httpCookieStorage = nil
        c.urlCredentialStorage = nil
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 30
        session = URLSession(configuration: c, delegate: delegate, delegateQueue: nil)
    }

    public func get(_ url: URL, headers: [String: String], timeout: TimeInterval, maxBytes: Int) async throws -> HTTPResponse {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let session = self.session
        return try await withThrowingTaskGroup(of: HTTPResponse.self) { group in
            group.addTask {
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    let http = response as? HTTPURLResponse
                    var data = Data()
                    var truncated = false
                    var chunk = [UInt8]()
                    chunk.reserveCapacity(65_536)
                    for try await b in bytes {
                        chunk.append(b)
                        if chunk.count >= 65_536 { data.append(contentsOf: chunk); chunk.removeAll(keepingCapacity: true) }
                        if data.count + chunk.count >= maxBytes { truncated = true; break }
                    }
                    data.append(contentsOf: chunk)
                    if data.count > maxBytes { data = data.prefix(maxBytes) }
                    var h: [String: String] = [:]
                    for (k, v) in http?.allHeaderFields ?? [:] { h["\(k)".lowercased()] = "\(v)" }
                    return HTTPResponse(status: http?.statusCode ?? 0, url: response.url ?? url, headers: h, body: data, truncated: truncated)
                } catch let e as URLError where e.code == .timedOut {
                    throw WebError.timedOut(Int(timeout))
                } catch let e as URLError {
                    throw WebError.network(e.localizedDescription)
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout + 2))
                throw WebError.timedOut(Int(timeout))
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw WebError.network("no response") }
            return first
        }
    }
}

// MARK: SSRF guard

public enum WebSafety {
    /// Why this URL may not be opened, or nil if it looks like a public web address.
    public static func problem(with url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return "only http and https addresses are allowed"
        }
        if url.user != nil || url.password != nil { return "addresses with a user name or password aren't allowed" }
        guard let rawHost = url.host, !rawHost.isEmpty else { return "the address has no host" }
        return problem(withHost: rawHost)
    }

    public static func problem(withHost rawHost: String) -> String? {
        var host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        while host.hasSuffix(".") { host.removeLast() }
        if host.isEmpty { return "the address has no host" }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host.hasSuffix(".internal")
            || host.hasSuffix(".home.arpa") || host == "metadata" {
            return "local network addresses (\(host)) aren't allowed"
        }
        if isIPAddress(host) {
            return isPrivateAddress(host) ? "private or local IP addresses (\(host)) aren't allowed" : nil
        }
        // Odd numeric forms (2130706433, 0x7f.1, 127.1) can still mean a local address.
        if host.allSatisfy({ $0.isHexDigit || $0 == "." || $0 == "x" }) && host.contains(where: \.isNumber) && !host.contains(where: { $0.isLetter && $0 != "x" && !$0.isHexDigit }) {
            if !host.contains(where: { $0.isLetter }) || host.hasPrefix("0x") || host.contains(".0x") {
                return "numeric host forms like \(host) aren't allowed"
            }
        }
        return nil
    }

    public static func isIPAddress(_ s: String) -> Bool {
        var v4 = in_addr(), v6 = in6_addr()
        return inet_pton(AF_INET, s, &v4) == 1 || inet_pton(AF_INET6, s, &v6) == 1
    }

    /// Loopback, private, link-local, CGNAT, multicast, unspecified and similar non-public ranges.
    public static func isPrivateAddress(_ raw: String) -> Bool {
        var s = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if let pct = s.firstIndex(of: "%") { s = String(s[..<pct]) }
        var v4 = in_addr()
        if inet_pton(AF_INET, s, &v4) == 1 {
            let b = withUnsafeBytes(of: v4.s_addr) { Array($0) }
            return isPrivateV4(b)
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, s, &v6) == 1 else { return true }   // unparseable: treat as unsafe
        let b = withUnsafeBytes(of: v6) { Array($0) }
        if b.allSatisfy({ $0 == 0 }) { return true }                                  // ::
        if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }            // ::1
        if b[0] & 0xfe == 0xfc { return true }                                         // fc00::/7
        if b[0] == 0xfe && b[1] & 0xc0 == 0x80 { return true }                         // fe80::/10
        if b[0] == 0xfe && b[1] & 0xc0 == 0xc0 { return true }                         // fec0::/10 (old site-local)
        if b[0] == 0xff { return true }                                                // multicast
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff { return isPrivateV4(Array(b[12..<16])) } // ::ffff:a.b.c.d
        if b[0..<12].allSatisfy({ $0 == 0 }) { return isPrivateV4(Array(b[12..<16])) } // ::a.b.c.d
        if b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xff && b[3] == 0x9b { return isPrivateV4(Array(b[12..<16])) } // 64:ff9b::/96
        if b[0] == 0x20 && b[1] == 0x02 { return isPrivateV4(Array(b[2..<6])) }       // 2002::/16 (6to4)
        return false
    }

    static func isPrivateV4(_ b: [UInt8]) -> Bool {
        guard b.count == 4 else { return true }
        switch (b[0], b[1]) {
        case (0, _), (10, _), (127, _): return true
        case (100, 64...127): return true
        case (169, 254): return true
        case (172, 16...31): return true
        case (192, 168): return true
        case (198, 18...19): return true
        default: break
        }
        if b[0] == 192 && b[1] == 0 && (b[2] == 0 || b[2] == 2) { return true }
        if b[0] >= 224 { return true }
        return false
    }

    /// All addresses a host name resolves to (empty if it doesn't resolve).
    public static func systemResolve(_ host: String) async -> [String] {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                var hints = addrinfo()
                hints.ai_socktype = SOCK_STREAM
                var res: UnsafeMutablePointer<addrinfo>?
                guard getaddrinfo(host, nil, &hints, &res) == 0, let first = res else { cont.resume(returning: []); return }
                defer { freeaddrinfo(first) }
                var out: [String] = []
                var p: UnsafeMutablePointer<addrinfo>? = first
                while let ai = p {
                    var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(ai.pointee.ai_addr, ai.pointee.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
                        out.append(String(cString: buf))
                    }
                    p = ai.pointee.ai_next
                }
                cont.resume(returning: out)
            }
        }
    }
}

// MARK: Fetching with safe redirects

public struct WebFetcher: Sendable {
    public static let browserUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"
    public static let defaultMaxBytes = 2_000_000
    public static let defaultTimeout: TimeInterval = 20

    public var client: any HTTPClient
    public var resolve: @Sendable (String) async -> [String]
    public var maxBytes: Int
    public var timeout: TimeInterval
    public var maxRedirects = 5

    public init(client: any HTTPClient = URLSessionHTTPClient.shared,
                resolve: @escaping @Sendable (String) async -> [String] = { await WebSafety.systemResolve($0) },
                maxBytes: Int = WebFetcher.defaultMaxBytes, timeout: TimeInterval = WebFetcher.defaultTimeout) {
        self.client = client
        self.resolve = resolve
        self.maxBytes = maxBytes
        self.timeout = timeout
    }

    /// Turns what a model typed into a URL (adds https:// when the scheme is missing).
    public static func parseURL(_ raw: String) throws -> URL {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>\"'")))
        guard !text.isEmpty else { throw WebError.badURL("empty") }
        if !text.contains("://") && !text.lowercased().hasPrefix("file:") && !text.lowercased().hasPrefix("data:")
            && !text.lowercased().hasPrefix("javascript:") {
            text = "https://" + text
        }
        guard let url = URL(string: text) ?? URL(string: text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? "") else {
            throw WebError.badURL(raw)
        }
        return url
    }

    /// Checks the URL and every address its host resolves to.
    func checkSafe(_ url: URL) async throws {
        if let p = WebSafety.problem(with: url) { throw WebError.unsafe(p) }
        let host = url.host ?? ""
        if WebSafety.isIPAddress(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))) { return }
        let addresses = await resolve(host)
        guard !addresses.isEmpty else { throw WebError.network("couldn't find the server \(host) (DNS lookup failed)") }
        if let bad = addresses.first(where: WebSafety.isPrivateAddress) {
            throw WebError.unsafe("\(host) points to a private or local address (\(bad))")
        }
    }

    public func fetch(_ url: URL, accept: String = "text/html,application/xhtml+xml,application/json;q=0.9,text/plain;q=0.8,*/*;q=0.5") async throws -> HTTPResponse {
        var current = url
        let headers = ["User-Agent": Self.browserUserAgent, "Accept": accept, "Accept-Language": "en-US,en;q=0.9"]
        for _ in 0...maxRedirects {
            try await checkSafe(current)
            let response = try await client.get(current, headers: headers, timeout: timeout, maxBytes: maxBytes)
            if [301, 302, 303, 307, 308].contains(response.status), let loc = response.headers["location"],
               let next = URL(string: loc.trimmingCharacters(in: .whitespaces), relativeTo: current)?.absoluteURL {
                current = next
                continue
            }
            var r = response
            if r.body.count > maxBytes { r.body = r.body.prefix(maxBytes); r.truncated = true }
            return r
        }
        throw WebError.tooManyRedirects
    }
}

// MARK: HTML to readable text

public enum HTMLText {
    public struct Link: Equatable, Sendable {
        public var text: String
        public var url: String
    }

    public struct Page: Equatable, Sendable {
        public var title: String
        public var text: String
        public var links: [Link]
    }

    static func regex(_ p: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: [.caseInsensitive])
    }

    private static let comments = regex(#"<!--[\s\S]*?-->"#)
    private static let titleRE = regex(#"<title[^>]*>([\s\S]*?)</title\s*>"#)
    private static let baseRE = regex(#"<base\s[^>]*href\s*=\s*["']([^"']+)["']"#)
    private static let dropped = ["script", "style", "noscript", "svg", "template", "iframe", "head", "nav", "footer", "canvas", "select", "object"]
    private static let droppedRE = dropped.map { regex("<\($0)\\b[^>]*>[\\s\\S]*?</\($0)\\s*>") }
    private static let selfClosingDropped = regex(#"<(?:svg|iframe|script)\b[^>]*/>"#)
    private static let tagRE = regex(#"<(/?)([a-zA-Z][a-zA-Z0-9-]*)((?:[^>"']|"[^"]*"|'[^']*')*)>"#)
    private static let hrefRE = regex(#"\bhref\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#)

    private static let blockTags: Set<String> = ["p", "div", "section", "article", "main", "header", "aside", "blockquote", "pre",
                                                 "table", "tr", "dl", "dt", "dd", "figure", "figcaption", "hr", "address", "details", "summary", "form", "fieldset", "body", "html"]

    static func firstMatch(_ re: NSRegularExpression, in s: String, group: Int = 1) -> String? {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)),
              m.range(at: group).location != NSNotFound else { return nil }
        return ns.substring(with: m.range(at: group))
    }

    static func replaceAll(_ re: NSRegularExpression, in s: String, with t: String = " ") -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: t)
    }

    /// The inner part of the first `<tag>…</tag>` (to the LAST closing tag), if present.
    static func inner(_ tag: String, of s: String) -> String? {
        let lower = s.lowercased()
        guard let open = lower.range(of: "<\(tag)"), let gt = lower[open.upperBound...].firstIndex(of: ">"),
              let close = lower.range(of: "</\(tag)", options: .backwards), close.lowerBound > gt else { return nil }
        let next = lower[open.upperBound...].first
        guard next == ">" || next == " " || next == "\n" || next == "\t" || next == "\r" else { return nil }
        return String(s[s.index(after: gt)..<close.lowerBound])
    }

    public static func extract(_ html: String, baseURL: URL?) -> Page {
        var s = replaceAll(comments, in: html)
        let title = firstMatch(titleRE, in: s).map(inlineText) ?? ""
        var base = baseURL
        if let b = firstMatch(baseRE, in: s), let u = URL(string: decodeEntities(b), relativeTo: baseURL)?.absoluteURL { base = u }
        for re in droppedRE { s = replaceAll(re, in: s) }
        s = replaceAll(selfClosingDropped, in: s)
        // Prefer the page's main content when it has real text in it.
        var region = inner("body", of: s) ?? s
        for tag in ["main", "article"] {
            if let m = inner(tag, of: region), inlineText(m).count > 200 { region = m; break }
        }
        return render(region, base: base, title: title)
    }

    static func render(_ html: String, base: URL?, title: String) -> Page {
        let ns = html as NSString
        var out = ""
        var links: [Link] = []
        var seen = Set<String>()
        var listStack: [(ordered: Bool, n: Int)] = []
        var linkStart: (index: String.Index, href: String)?
        var preDepth = 0
        var cursor = 0

        func emitText(_ raw: String) {
            guard !raw.isEmpty else { return }
            if preDepth > 0 { out += decodeEntities(raw); return }
            let collapsed = raw.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            out += decodeEntities(collapsed)
        }
        func newline(_ n: Int = 1) {
            out += String(repeating: "\n", count: n)
        }
        /// Starts a new line unless the output already ends on one (ignoring trailing spaces).
        func lineBreak() {
            if let last = out.last(where: { $0 != " " && $0 != "\t" }), last != "\n" { out += "\n" }
        }

        let matches = tagRE.matches(in: html, range: NSRange(location: 0, length: ns.length))
        for m in matches {
            if m.range.location > cursor { emitText(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))) }
            cursor = m.range.location + m.range.length
            let closing = ns.substring(with: m.range(at: 1)) == "/"
            let name = ns.substring(with: m.range(at: 2)).lowercased()
            let attrs = ns.substring(with: m.range(at: 3))
            switch name {
            case "h1", "h2", "h3", "h4", "h5", "h6":
                if closing { newline(2) } else { newline(2); out += String(repeating: "#", count: Int(String(name.last!)) ?? 1) + " " }
            case "br":
                newline()
            case "ul", "ol":
                // Top-level lists get a blank line around them; nested lists stay tight under their item.
                if closing { if !listStack.isEmpty { listStack.removeLast() }; if listStack.isEmpty { newline() } else { lineBreak() } }
                else { if listStack.isEmpty { newline() }; listStack.append((name == "ol", 0)) }
            case "li":
                if !closing {
                    lineBreak()
                    let depth = max(listStack.count, 1)
                    out += String(repeating: "\u{1}", count: depth - 1)
                    if var top = listStack.last, top.ordered {
                        top.n += 1
                        listStack[listStack.count - 1] = top
                        out += "\(top.n). "
                    } else {
                        out += "- "
                    }
                }
            case "pre":
                if closing { preDepth = max(0, preDepth - 1); newline() } else { preDepth += 1; newline() }
            case "td", "th":
                if !closing { out += " | " }
            case "a":
                if closing {
                    if let start = linkStart {
                        let text = inlineText(String(out[start.index...]))
                        if let url = absoluteHTTP(start.href, base: base), !seen.contains(url) {
                            seen.insert(url)
                            links.append(Link(text: text, url: url))
                        }
                        linkStart = nil
                    }
                } else if let href = firstMatch(hrefRE, in: attrs, group: 1) ?? firstMatch(hrefRE, in: attrs, group: 2) ?? firstMatch(hrefRE, in: attrs, group: 3) {
                    linkStart = (out.endIndex, href)
                }
            default:
                if blockTags.contains(name) { newline() }
            }
        }
        if cursor < ns.length { emitText(ns.substring(from: cursor)) }
        return Page(title: title, text: tidy(out), links: links)
    }

    /// Trims every line, keeps list indentation, and allows at most one blank line in a row.
    static func tidy(_ s: String) -> String {
        var lines: [String] = []
        var blank = false
        for raw in s.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{1}", with: "  ")
                .replacingOccurrences(of: #"^( *)(-|\d+\.) +"#, with: "$1$2 ", options: .regularExpression)
            if line.trimmingCharacters(in: .whitespaces).isEmpty || line == "-" {
                if !lines.isEmpty { blank = true }
                continue
            }
            if blank { lines.append(""); blank = false }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    static func absoluteHTTP(_ raw: String, base: URL?) -> String? {
        let href = decodeEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !href.isEmpty, !href.hasPrefix("#") else { return nil }
        guard let url = URL(string: href, relativeTo: base)?.absoluteURL
                ?? URL(string: href.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? "", relativeTo: base)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url.absoluteString
    }

    /// Tags removed, entities decoded, whitespace collapsed: for titles and snippets.
    public static func inlineText(_ html: String) -> String {
        let noTags = replaceAll(tagRE, in: html, with: "")
        return decodeEntities(noTags).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—",
        "hellip": "…", "copy": "©", "reg": "®", "trade": "™", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "middot": "·", "bull": "•", "laquo": "«", "raquo": "»", "times": "×", "deg": "°", "euro": "€", "pound": "£",
        "yen": "¥", "cent": "¢", "sect": "§", "para": "¶", "shy": "", "zwj": "", "zwnj": "", "thinsp": " ", "ensp": " ", "emsp": " ",
        "eacute": "é", "egrave": "è", "aacute": "á", "agrave": "à", "oacute": "ó", "uacute": "ú", "iacute": "í", "ntilde": "ñ",
        "uuml": "ü", "ouml": "ö", "auml": "ä", "ccedil": "ç", "szlig": "ß", "rarr": "→", "larr": "←", "frac12": "½",
    ]
    private static let entityRE = regex(#"&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z][a-zA-Z0-9]{1,31});"#)

    public static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let ns = s as NSString
        var out = ""
        var cursor = 0
        for m in entityRE.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            cursor = m.range.location + m.range.length
            let body = ns.substring(with: m.range(at: 1))
            var replacement: String?
            if body.hasPrefix("#x") || body.hasPrefix("#X") {
                replacement = UInt32(body.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else if body.hasPrefix("#") {
                replacement = UInt32(body.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                replacement = named[body] ?? named[body.lowercased()]
            }
            out += replacement ?? ns.substring(with: m.range)
        }
        out += ns.substring(from: cursor)
        return out
    }
}

// MARK: Web search (no API key)

public struct SearchResult: Equatable, Sendable {
    public var title: String
    public var url: String
    public var snippet: String
    public init(title: String, url: String, snippet: String) {
        self.title = title
        self.url = url
        self.snippet = snippet
    }
}

public enum SearchParse: Equatable, Sendable {
    case results([SearchResult])
    /// The engine answered with a bot check / captcha instead of results.
    case blocked
}

public protocol SearchEngine: Sendable {
    var name: String { get }
    func url(for query: String) -> URL
    func parse(_ html: String, status: Int) -> SearchParse
}

enum SearchURL {
    static func encode(_ q: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return q.addingPercentEncoding(withAllowedCharacters: allowed) ?? q
    }

    /// Splits HTML into chunks that each start at `marker`.
    static func blocks(_ html: String, marker: String) -> [String] {
        var parts = html.components(separatedBy: marker)
        guard parts.count > 1 else { return [] }
        parts.removeFirst()
        return parts
    }

    static func capture(_ pattern: String, in s: String) -> String? {
        HTMLText.firstMatch(HTMLText.regex(pattern), in: s)
    }

    static func clean(_ results: [SearchResult]) -> [SearchResult] {
        var seen = Set<String>()
        return results.filter { r in
            guard let u = URL(string: r.url), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  !r.title.isEmpty, !seen.contains(r.url) else { return false }
            seen.insert(r.url)
            return true
        }
    }
}

public struct DuckDuckGoEngine: SearchEngine {
    public init() {}
    public let name = "DuckDuckGo"
    public func url(for query: String) -> URL { URL(string: "https://html.duckduckgo.com/html/?q=" + SearchURL.encode(query))! }

    public static func isChallenge(_ html: String, status: Int) -> Bool {
        let l = html.lowercased()
        return status == 202 || status == 403 || status == 429 || l.contains("anomaly-modal") || l.contains("challenge-form")
            || l.contains("bots use duckduckgo too") || l.contains("anomaly.js")
    }

    /// `//duckduckgo.com/l/?uddg=<encoded>&rut=…` → the real address.
    public static func decodeRedirect(_ raw: String) -> String {
        let href = HTMLText.decodeEntities(raw)
        let full = href.hasPrefix("//") ? "https:" + href : (href.hasPrefix("/") ? "https://duckduckgo.com" + href : href)
        if let c = URLComponents(string: full), c.path.hasPrefix("/l/"),
           let target = c.queryItems?.first(where: { $0.name == "uddg" })?.value, !target.isEmpty {
            return target
        }
        return full
    }

    public func parse(_ html: String, status: Int) -> SearchParse {
        if Self.isChallenge(html, status: status) { return .blocked }
        var out: [SearchResult] = []
        for block in SearchURL.blocks(html, marker: "class=\"result__a\"") {
            guard let href = SearchURL.capture(#"href="([^"]+)""#, in: String(block.prefix(3000))) else { continue }
            let title = SearchURL.capture(#"^[^>]*>([\s\S]*?)</a>"#, in: block).map(HTMLText.inlineText) ?? ""
            let snippet = SearchURL.capture(#"class="result__snippet"[^>]*>([\s\S]*?)</(?:a|div|td)>"#, in: block).map(HTMLText.inlineText) ?? ""
            let url = Self.decodeRedirect(href)
            if url.contains("duckduckgo.com/y.js") || url.contains("ad_domain=") { continue }   // ads
            out.append(SearchResult(title: title, url: url, snippet: snippet))
        }
        return .results(SearchURL.clean(out))
    }
}

public struct BingEngine: SearchEngine {
    public init() {}
    public let name = "Bing"
    public func url(for query: String) -> URL { URL(string: "https://www.bing.com/search?q=" + SearchURL.encode(query) + "&setlang=en")! }

    /// `https://www.bing.com/ck/a?…&u=a1<base64url>` → the real address.
    public static func decodeRedirect(_ raw: String) -> String {
        let href = HTMLText.decodeEntities(raw)
        guard let c = URLComponents(string: href), (c.host ?? "").hasSuffix("bing.com"), c.path.hasPrefix("/ck/"),
              var u = c.queryItems?.first(where: { $0.name == "u" })?.value, u.hasPrefix("a1") else { return href }
        u.removeFirst(2)
        var b64 = u.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64), let s = String(data: data, encoding: .utf8), s.hasPrefix("http") else { return href }
        return s
    }

    public func parse(_ html: String, status: Int) -> SearchParse {
        let l = html.lowercased()
        if status == 429 || status == 403 || l.contains("captcha") && !l.contains("b_algo") { return .blocked }
        var out: [SearchResult] = []
        for block in SearchURL.blocks(html, marker: "class=\"b_algo\"") {
            let body = block.components(separatedBy: "class=\"b_algo\"").first ?? block
            guard let h2 = SearchURL.capture(#"<h2[^>]*>([\s\S]*?)</h2>"#, in: body),
                  let href = SearchURL.capture(#"href="([^"]+)""#, in: h2) else { continue }
            let title = HTMLText.inlineText(h2)
            let snippet = (SearchURL.capture(#"<p[^>]*>([\s\S]*?)</p>"#, in: body)
                           ?? SearchURL.capture(#"class="b_caption"[^>]*>([\s\S]*?)</div>"#, in: body)).map(HTMLText.inlineText) ?? ""
            out.append(SearchResult(title: title, url: Self.decodeRedirect(href), snippet: snippet))
        }
        return .results(SearchURL.clean(out))
    }
}

public struct BraveEngine: SearchEngine {
    public init() {}
    public let name = "Brave Search"
    public func url(for query: String) -> URL { URL(string: "https://search.brave.com/search?q=" + SearchURL.encode(query) + "&source=web")! }

    public func parse(_ html: String, status: Int) -> SearchParse {
        let l = html.lowercased()
        if status == 429 || status == 403 || (l.contains("captcha") && !l.contains("data-type=\"web\"")) { return .blocked }
        var out: [SearchResult] = []
        for block in SearchURL.blocks(html, marker: "data-type=\"web\"") {
            guard let href = SearchURL.capture(#"<a[^>]*\shref="(https?://[^"]+)""#, in: block) else { continue }
            let title = (SearchURL.capture(#"class="title[^"]*"[^>]*title="([^"]*)""#, in: block).map(HTMLText.inlineText)
                         ?? SearchURL.capture(#"class="title[^"]*"[^>]*>([\s\S]*?)</div>"#, in: block).map(HTMLText.inlineText)) ?? ""
            let snippet = (SearchURL.capture(#"class="generic-snippet[^"]*"[^>]*>\s*<div[^>]*>([\s\S]*?)</div>"#, in: block)
                           ?? SearchURL.capture(#"class="snippet-description[^"]*"[^>]*>([\s\S]*?)</(?:p|div)>"#, in: block)
                           ?? SearchURL.capture(#"class="description[^"]*"[^>]*>([\s\S]*?)</div>"#, in: block)).map(HTMLText.inlineText) ?? ""
            out.append(SearchResult(title: title, url: HTMLText.decodeEntities(href), snippet: snippet))
        }
        return .results(SearchURL.clean(out))
    }
}

public struct WebSearcher: Sendable {
    public var fetcher: WebFetcher
    public var engines: [any SearchEngine]
    public var maxResults = 8
    public static let failedPrefix = "SEARCH FAILED"

    public init(fetcher: WebFetcher = WebFetcher(), engines: [any SearchEngine] = [DuckDuckGoEngine(), BingEngine(), BraveEngine()]) {
        self.fetcher = fetcher
        self.engines = engines
    }

    /// Tries each engine in turn. The text is written for the model.
    public func search(_ query: String) async -> String {
        var notes: [String] = []
        var emptyEngines: [String] = []
        for engine in engines {
            do {
                let r = try await fetcher.fetch(engine.url(for: query), accept: "text/html,application/xhtml+xml")
                let html = String(decoding: r.body, as: UTF8.self)
                if r.status >= 500 || (r.status >= 400 && r.status != 403 && r.status != 429) {
                    notes.append("\(engine.name): HTTP \(r.status)")
                    continue
                }
                switch engine.parse(html, status: r.status) {
                case .blocked:
                    notes.append("\(engine.name): blocked by a bot check")
                case .results(let results) where results.isEmpty:
                    emptyEngines.append(engine.name)
                case .results(let results):
                    var text = "Web results for “\(query)” (from \(engine.name)):\n"
                    for (i, res) in results.prefix(maxResults).enumerated() {
                        text += "\n\(i + 1). \(res.title)\n   \(res.url)"
                        if !res.snippet.isEmpty { text += "\n   \(res.snippet.count > 300 ? String(res.snippet.prefix(300)) + "…" : res.snippet)" }
                    }
                    text += "\n\nOpen a result with web_fetch to read the page itself before relying on it."
                    return text
                }
            } catch {
                notes.append("\(engine.name): " + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            }
        }
        if emptyEngines.isEmpty {
            return "\(Self.failedPrefix): every search engine failed (\(notes.joined(separator: "; "))). "
                + "This says NOTHING about whether “\(query)” exists. Don't tell the user it doesn't exist. "
                + "Instead use web_fetch on likely addresses: any URL the user gave, the official site (for example https://www.apple.com/… for an Apple product), "
                + "a Wikipedia page (https://en.wikipedia.org/wiki/…), or official docs. You can also try web_search again with different words."
        }
        var text = "No results for “\(query)” from \(emptyEngines.joined(separator: ", "))."
        if !notes.isEmpty { text += " (Also tried: \(notes.joined(separator: "; ")).)" }
        text += " An empty search doesn't prove it doesn't exist: try different or shorter words, and web_fetch likely official URLs before concluding anything."
        return text
    }
}

// MARK: The tools

public struct WebFetchTool: MeepleTool {
    public static let name = "web_fetch"
    public nonisolated static let maxOutputCharacters = 20_000
    public var fetcher: WebFetcher

    public init(fetcher: WebFetcher = WebFetcher()) { self.fetcher = fetcher }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: Self.name,
            description: "Open a web page (GET only) and read it as plain text: title, headings, main text and a list of its links. Use it for any URL the user gives you, official sites, docs, Wikipedia, and to read search results. Works with HTML, JSON and plain text. Only public http/https sites.",
            parameters: .objectSchema(["url": "The full address, like https://www.apple.com/apple-homeview/"], required: ["url"]),
            risk: .safe)
    }

    public func summary(for arguments: JSONValue) -> String { "Open " + (arguments["url"]?.stringValue ?? "a web page") }

    public func run(_ arguments: JSONValue, context: ToolContext) async throws -> String {
        let raw = try requiredString(arguments, "url")
        let url = try WebFetcher.parseURL(raw)
        let r = try await fetcher.fetch(url)
        return Self.describe(r)
    }

    nonisolated static func size(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1f MB", Double(n) / 1_000_000) : "\(max(1, n / 1000)) KB"
    }

    /// The page as text for the model.
    public nonisolated static func describe(_ r: HTTPResponse, limit: Int = 20_000) -> String {
        let type = r.contentType.isEmpty ? sniffType(r.body) : r.contentType
        let ok = (200..<300).contains(r.status)
        var head = ok ? "Fetched \(r.url.absoluteString) (HTTP \(r.status), \(type.isEmpty ? "unknown type" : type), \(size(r.body.count))"
                      : "Error: HTTP \(r.status) \(HTTPURLResponse.localizedString(forStatusCode: r.status)) from \(r.url.absoluteString) (\(size(r.body.count))"
        head += r.truncated ? ", cut at the \(size(r.body.count)) download cap)" : ")"
        if !ok && r.status == 0 { head = "Error: no HTTP answer from \(r.url.absoluteString)" }
        let budget = ok ? limit : min(limit, 3_000)

        if type.contains("pdf") {
            return head + "\nThis is a PDF document. web_fetch can't read PDF contents; tell the user the link, or look for an HTML version of the page."
        }
        let textual = type.isEmpty || type.hasPrefix("text/") || type.contains("json") || type.contains("xml") || type.contains("javascript") || type.contains("csv")
        if !textual {
            return head + "\nThis is a binary file (\(type)), not a web page, so there's no text to show."
        }
        let body = String(decoding: r.body, as: UTF8.self)
        let isHTML = type.contains("html") || (type.isEmpty && body.prefix(2000).lowercased().contains("<html"))
        guard isHTML else {
            let cut = body.count > budget
            return head + "\n\n" + (cut ? String(body.prefix(budget)) + "\n\n[Truncated: \(body.count - budget) more characters not shown.]" : body)
        }
        let page = HTMLText.extract(body, baseURL: r.url)
        var out = head
        if !page.title.isEmpty { out += "\nTitle: \(page.title)" }
        out += "\n\n"
        let linkBudget = min(4_000, budget / 4)
        let textBudget = budget - linkBudget
        if page.text.isEmpty {
            out += "(The page has no readable text without JavaScript. Try another URL for the same thing, or a search.)"
        } else if page.text.count > textBudget {
            out += String(page.text.prefix(textBudget)) + "\n\n[Truncated: the page text has \(page.text.count - textBudget) more characters.]"
        } else {
            out += page.text
        }
        if !page.links.isEmpty {
            var lines = "\n\nLinks on the page:"
            var shown = 0
            for l in page.links {
                let line = "\n- " + (l.text.isEmpty ? "" : (l.text.count > 80 ? String(l.text.prefix(80)) + "…" : l.text) + ": ") + l.url
                if lines.count + line.count > linkBudget { break }
                lines += line
                shown += 1
            }
            if shown < page.links.count { lines += "\n(\(page.links.count - shown) more links not shown.)" }
            out += lines
        }
        return out
    }

    nonisolated static func sniffType(_ data: Data) -> String {
        let p = Array(data.prefix(8))
        if p.starts(with: [0x25, 0x50, 0x44, 0x46]) { return "application/pdf" }
        if p.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if p.starts(with: [0xFF, 0xD8]) { return "image/jpeg" }
        if p.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return "application/zip" }
        return ""
    }
}

public struct WebSearchTool: MeepleTool {
    public static let name = "web_search"
    public var searcher: WebSearcher

    public init(searcher: WebSearcher = WebSearcher()) { self.searcher = searcher }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: Self.name,
            description: "Search the web and get up to 8 results (title, address, snippet). Then read the best ones with web_fetch. Use this instead of curl or scraping search engines with run_command.",
            parameters: .objectSchema(["query": "What to search for."], required: ["query"]),
            risk: .safe)
    }

    public func summary(for arguments: JSONValue) -> String { "Search the web for " + (arguments["query"]?.stringValue ?? "?") }

    public func run(_ arguments: JSONValue, context: ToolContext) async throws -> String {
        let query = try requiredString(arguments, "query").trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count <= 500 else { throw ToolError.invalid("The search is too long (max 500 characters).") }
        return await searcher.search(query)
    }
}
