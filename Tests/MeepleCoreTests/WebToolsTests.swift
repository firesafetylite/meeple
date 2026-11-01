import XCTest
@testable import MeepleCore

/// A fake web: answers by URL, records what was asked, never touches the network.
final class FakeHTTP: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [(url: URL, headers: [String: String], maxBytes: Int)] = []
    var requests: [(url: URL, headers: [String: String], maxBytes: Int)] { lock.withLock { _requests } }
    let handler: @Sendable (URL) throws -> HTTPResponse

    init(_ handler: @escaping @Sendable (URL) throws -> HTTPResponse) { self.handler = handler }

    func get(_ url: URL, headers: [String: String], timeout: TimeInterval, maxBytes: Int) async throws -> HTTPResponse {
        lock.withLock { _requests.append((url, headers, maxBytes)) }
        var r = try handler(url)
        if r.body.count > maxBytes { r.body = r.body.prefix(maxBytes); r.truncated = true }
        return r
    }
}

func html(_ s: String, _ url: URL, status: Int = 200, type: String = "text/html; charset=utf-8") -> HTTPResponse {
    HTTPResponse(status: status, url: url, headers: ["Content-Type": type], body: Data(s.utf8))
}

let publicResolver: @Sendable (String) async -> [String] = { host in
    switch host {
    case "evil.example": return ["10.0.0.5"]
    case "sneaky.example": return ["93.184.216.34", "127.0.0.1"]
    case "nowhere.example": return []
    default: return ["93.184.216.34"]
    }
}

func fetcher(_ client: FakeHTTP, maxBytes: Int = WebFetcher.defaultMaxBytes) -> WebFetcher {
    WebFetcher(client: client, resolve: publicResolver, maxBytes: maxBytes, timeout: 5)
}

// MARK: Fixtures shaped like the real result pages (Oct 2026)

enum Fixtures {
    static let ddg = """
    <html><body><div class="results">
    <div class="result results_links results_links_deep result--ad">
      <h2 class="result__title"><a rel="nofollow" class="result__a" href="https://duckduckgo.com/y.js?ad_domain=shop.example&amp;u3=x">Buy stuff</a></h2>
    </div>
    <div class="result results_links results_links_deep web-result">
      <h2 class="result__title"><a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.apple.com%2Fapple%2Dhomeview%2F&amp;rut=abc123">Apple <b>HomeView</b> - Apple</a></h2>
      <a class="result__snippet" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.apple.com%2Fapple%2Dhomeview%2F">Meet <b>Apple HomeView</b> &mdash; the home hub &amp; more.</a>
    </div>
    <div class="result results_links results_links_deep web-result">
      <h2 class="result__title"><a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fen.wikipedia.org%2Fwiki%2FApple_HomeView%3Fa%3D1%26b%3D2&amp;rut=def">Apple HomeView - Wikipedia</a></h2>
      <a class="result__snippet" href="#">An encyclopedia entry.</a>
    </div>
    </div></body></html>
    """

    static let ddgChallenge = """
    <html><body><div class="anomaly-modal__mask"><form id="challenge-form" action="//duckduckgo.com/anomaly.js">
    Unfortunately, bots use DuckDuckGo too. Please complete the following challenge.</form></div></body></html>
    """

    // u=a1 + base64url("https://www.apple.com/apple-homeview/")
    static let bing = """
    <html><body><ol id="b_results">
    <li class="b_algo" data-id=""><div class="b_tpcn"><a class="tilk" href="https://www.bing.com/ck/a?!&amp;&amp;p=1&amp;u=a1aHR0cHM6Ly93d3cuYXBwbGUuY29tL2FwcGxlLWhvbWV2aWV3Lw&amp;ntb=1"><div class="tptt">Apple</div></a></div>
      <h2 class=""><a href="https://www.bing.com/ck/a?!&amp;&amp;p=1&amp;u=a1aHR0cHM6Ly93d3cuYXBwbGUuY29tL2FwcGxlLWhvbWV2aWV3Lw&amp;ntb=1" h="ID=SERP,5100.1">Apple <strong>HomeView</strong> - Apple</a></h2>
      <div class="b_caption" role="contentinfo"><p class="b_lineclamp2">Apple HomeView puts your home &#8212; lights, cameras &amp; more &#x2014; in one place.</p></div>
    </li>
    <li class="b_algo"><h2><a href="https://support.apple.com/homeview">HomeView support</a></h2>
      <div class="b_caption"><p>Set up and use HomeView.</p></div></li>
    <li class="b_ans">not a result</li>
    </ol></body></html>
    """

    static let brave = """
    <html><body><div id="results">
    <div class="snippet svelte-1" data-pos="1" data-type="web" data-macro="">
      <a href="https://www.apple.com/apple-homeview/" target="_self" class="svelte-1 l1"><div class="site-name-wrapper">apple.com</div>
      <div class="title search-snippet-title line-clamp-1 svelte-1" title="Apple HomeView - Apple">Apple HomeView - Apple</div></a>
      <div class="generic-snippet svelte-1"><div class="content desktop-default-regular t-primary line-clamp-dynamic svelte-1">The new <strong>Apple HomeView</strong> brings it all together.</div></div>
    </div>
    <div class="snippet svelte-1" data-pos="2" data-type="web">
      <a href="https://www.theverge.com/apple-homeview-review" class="svelte-1 l1">
      <div class="title search-snippet-title svelte-1">HomeView review &amp; verdict</div></a>
      <div class="snippet-description">A long look.</div>
    </div>
    </div></body></html>
    """

    static let article = """
    <!DOCTYPE html><html><head><title>Widgets &amp; Gadgets | Example</title>
    <style>body{color:red}</style><script>var x = "<p>not text</p>";</script></head>
    <body><nav><a href="/menu">Menu link</a> Navigation stuff</nav>
    <!-- a comment <p>hidden</p> -->
    <main>
      <h1>All about &lt;widgets&gt;</h1>
      <p>Widgets are small &amp; useful.&nbsp;They cost &#36;5 or &#x20AC;4 &mdash; cheap. Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua.</p>
      <h2>Kinds</h2>
      <ul><li>Round<ul><li>Small</li><li>Large</li></ul></li><li>Square</li></ul>
      <ol><li>First</li><li>Second</li></ol>
      <p>Read <a href="/docs/start?x=1&amp;y=2">the docs</a>, the <a href='https://other.example/page'>other site</a>, or <a href="mailto:a@b.c">mail</a> and <a href="#top">top</a>. Ut enim ad minim veniam, quis nostrud exercitation ullamco laboris.</p>
      <script>alert("no")</script>
      <noscript>Enable JS</noscript>
    </main>
    <footer>Footer text</footer></body></html>
    """
}

// MARK: HTML to text

final class HTMLTextTests: XCTestCase {
    let base = URL(string: "https://example.com/blog/post")!

    func testExtractsTitleHeadingsListsAndLinks() {
        let page = HTMLText.extract(Fixtures.article, baseURL: base)
        XCTAssertEqual(page.title, "Widgets & Gadgets | Example")
        XCTAssertTrue(page.text.contains("# All about <widgets>"), page.text)
        XCTAssertTrue(page.text.contains("## Kinds"), page.text)
        XCTAssertTrue(page.text.contains("Widgets are small & useful. They cost $5 or €4 — cheap."), page.text)
        XCTAssertTrue(page.text.contains("- Round\n  - Small\n  - Large\n- Square"), page.text)
        XCTAssertTrue(page.text.contains("1. First\n2. Second"), page.text)
        for gone in ["not text", "alert", "Enable JS", "hidden", "color:red", "Navigation stuff", "Footer text"] {
            XCTAssertFalse(page.text.contains(gone), "\(gone) leaked: \(page.text)")
        }
        XCTAssertEqual(page.links.map(\.url), ["https://example.com/docs/start?x=1&y=2", "https://other.example/page"])
        XCTAssertEqual(page.links.first?.text, "the docs")
    }

    func testListMarkersKeepOneSpace() {
        XCTAssertEqual(HTMLText.tidy("-   Apple\n\u{1}-  Small\n3.    Three"), "- Apple\n  - Small\n3. Three")
    }

    func testEntities() {
        XCTAssertEqual(HTMLText.decodeEntities("a &amp; b &lt;c&gt; &quot;d&quot; &#39;e&#39; &#x1F600; &unknown; &copy;"), "a & b <c> \"d\" 'e' 😀 &unknown; ©")
        XCTAssertEqual(HTMLText.inlineText("  <b>Bold</b>\n  &amp;   <i>more</i> "), "Bold & more")
    }

    func testBodyWithoutMainAndBaseTag() {
        let page = HTMLText.extract("<html><head><base href=\"https://cdn.example/x/\"></head><body><p>Hi <a href=\"y\">y</a></p></body></html>", baseURL: base)
        XCTAssertEqual(page.text, "Hi y")
        XCTAssertEqual(page.links.map(\.url), ["https://cdn.example/x/y"])
    }
}

// MARK: SSRF guard

final class WebSafetyTests: XCTestCase {
    func blocked(_ s: String) -> Bool { WebSafety.problem(with: URL(string: s)!) != nil }

    func testBlocksLocalAndPrivate() {
        for u in ["http://localhost/", "http://LOCALHOST:8080/x", "http://app.localhost/", "http://printer.local/", "http://127.0.0.1/",
                  "http://127.1.2.3:9/", "http://10.1.2.3/", "http://192.168.1.1/", "http://172.16.0.1/", "http://172.31.255.255/",
                  "http://169.254.169.254/latest/meta-data/", "http://100.64.0.1/", "http://0.0.0.0/", "http://[::1]/", "http://[fe80::1]/",
                  "http://[fd00::1]/", "http://[::ffff:127.0.0.1]/", "http://[::ffff:10.0.0.1]/", "http://224.0.0.1/",
                  "file:///etc/passwd", "ftp://example.com/", "javascript:alert(1)", "http://user:pass@example.com/",
                  "http://2130706433/", "http://0x7f000001/"] {
            XCTAssertTrue(blocked(u), u)
        }
    }

    func testAllowsPublic() {
        for u in ["https://www.apple.com/apple-homeview/", "http://example.com", "https://8.8.8.8/", "https://[2606:4700::1111]/",
                  "https://172.32.0.1/", "https://192.169.0.1/", "https://en.wikipedia.org/wiki/Apple"] {
            XCTAssertFalse(blocked(u), u)
        }
    }

    func testFetchRefusesBeforeAnyRequest() async {
        let client = FakeHTTP { url in html("x", url) }
        for raw in ["http://127.0.0.1/admin", "http://10.0.0.8/", "http://192.168.0.1/", "http://169.254.169.254/", "http://[::1]/", "http://localhost/", "file:///etc/passwd"] {
            do {
                _ = try await fetcher(client).fetch(try WebFetcher.parseURL(raw))
                XCTFail("fetched \(raw)")
            } catch let e as WebError {
                guard case .unsafe = e else { return XCTFail("\(raw): \(e)") }
            } catch { XCTFail("\(raw): \(error)") }
        }
        XCTAssertTrue(client.requests.isEmpty)
    }

    func testHostThatResolvesPrivateIsRefused() async {
        let client = FakeHTTP { url in html("x", url) }
        for host in ["evil.example", "sneaky.example"] {
            do { _ = try await fetcher(client).fetch(URL(string: "https://\(host)/")!); XCTFail(host) }
            catch let e as WebError { guard case .unsafe = e else { return XCTFail("\(e)") } }
            catch { XCTFail("\(error)") }
        }
        XCTAssertTrue(client.requests.isEmpty)
    }

    func testRedirectIntoPrivateAddressIsRefused() async {
        let client = FakeHTTP { url in
            if url.host == "public.example" { return HTTPResponse(status: 302, url: url, headers: ["Location": "http://169.254.169.254/latest/meta-data/"]) }
            return html("secret", url)
        }
        do { _ = try await fetcher(client).fetch(URL(string: "https://public.example/go")!); XCTFail("followed") }
        catch let e as WebError { guard case .unsafe = e else { return XCTFail("\(e)") } }
        catch { XCTFail("\(error)") }
        XCTAssertEqual(client.requests.map(\.url.host), ["public.example"])
    }

    func testRedirectsAreFollowedAndCapped() async throws {
        let client = FakeHTTP { url in
            if url.path == "/old" { return HTTPResponse(status: 301, url: url, headers: ["location": "/new"]) }
            return html("<title>New</title><p>Moved here</p>", url)
        }
        let r = try await fetcher(client).fetch(URL(string: "https://example.com/old")!)
        XCTAssertEqual(r.url.absoluteString, "https://example.com/new")
        XCTAssertEqual(r.status, 200)

        let loop = FakeHTTP { url in HTTPResponse(status: 302, url: url, headers: ["Location": url.absoluteString]) }
        do { _ = try await fetcher(loop).fetch(URL(string: "https://example.com/a")!); XCTFail("no cap") }
        catch { XCTAssertEqual(error as? WebError, .tooManyRedirects) }
    }

    func testSendsBrowserAgentAndNoCredentials() async throws {
        let client = FakeHTTP { url in html("ok", url) }
        _ = try await fetcher(client).fetch(URL(string: "https://example.com/")!)
        let headers = try XCTUnwrap(client.requests.first?.headers)
        XCTAssertTrue(headers["User-Agent"]?.contains("Mozilla/5.0") == true)
        XCTAssertNil(headers["Cookie"])
        XCTAssertNil(headers["Authorization"])
    }
}

// MARK: web_fetch output

final class WebFetchTests: XCTestCase {
    func testDescribesHTMLPage() async throws {
        let client = FakeHTTP { url in html(Fixtures.article, url) }
        let r = try await fetcher(client).fetch(try WebFetcher.parseURL("example.com/blog/post"))
        XCTAssertEqual(client.requests.first?.url.absoluteString, "https://example.com/blog/post")
        let out = WebFetchTool.describe(r)
        XCTAssertTrue(out.hasPrefix("Fetched https://example.com/blog/post (HTTP 200, text/html"), out)
        XCTAssertTrue(out.contains("Title: Widgets & Gadgets | Example"))
        XCTAssertTrue(out.contains("Links on the page:\n- the docs: https://example.com/docs/start?x=1&y=2"), out)
    }

    func testHTTPErrorIsClear() {
        let r = html("<h1>Not here</h1>", URL(string: "https://example.com/missing")!, status: 404)
        let out = WebFetchTool.describe(r)
        XCTAssertTrue(out.hasPrefix("Error: HTTP 404"), out)
        XCTAssertTrue(out.contains("Not here"))
    }

    func testJSONTextPDFAndBinary() {
        let u = URL(string: "https://api.example.com/x")!
        let json = WebFetchTool.describe(html(#"{"a": 1}"#, u, type: "application/json"))
        XCTAssertTrue(json.hasSuffix(#"{"a": 1}"#), json)
        let pdf = WebFetchTool.describe(HTTPResponse(status: 200, url: u, headers: ["content-type": "application/pdf"], body: Data("%PDF-1.7".utf8)))
        XCTAssertTrue(pdf.contains("PDF"), pdf)
        let bin = WebFetchTool.describe(HTTPResponse(status: 200, url: u, headers: ["content-type": "image/png"], body: Data([0x89, 0x50, 0x4E, 0x47])))
        XCTAssertTrue(bin.contains("binary file (image/png)"), bin)
    }

    func testOutputIsCappedWithTruncatedNote() {
        let big = "<html><body><main><p>" + String(repeating: "word ", count: 20_000) + "</p></main></body></html>"
        let out = WebFetchTool.describe(html(big, URL(string: "https://example.com/")!))
        XCTAssertLessThan(out.count, WebFetchTool.maxOutputCharacters + 500)
        XCTAssertTrue(out.contains("[Truncated:"), String(out.suffix(200)))
    }

    func testDownloadIsCappedAtMaxBytes() async throws {
        let client = FakeHTTP { url in html(String(repeating: "a", count: 50_000), url, type: "text/plain") }
        let r = try await fetcher(client, maxBytes: 10_000).fetch(URL(string: "https://example.com/big.txt")!)
        XCTAssertEqual(client.requests.first?.maxBytes, 10_000)
        XCTAssertEqual(r.body.count, 10_000)
        XCTAssertTrue(r.truncated)
        XCTAssertTrue(WebFetchTool.describe(r).contains("download cap"))
    }

    func testDefaultsAreSane() {
        let f = WebFetcher(client: FakeHTTP { url in html("", url) })
        XCTAssertEqual(f.maxBytes, 2_000_000)
        XCTAssertTrue((15...20).contains(f.timeout))
    }

    func testTimeoutBecomesAClearError() async {
        let client = FakeHTTP { _ in throw WebError.timedOut(5) }
        do { _ = try await fetcher(client).fetch(URL(string: "https://slow.example/")!); XCTFail() }
        catch { XCTAssertEqual((error as? WebError)?.errorDescription, "The site didn't answer within 5 seconds.") }
    }
}

// MARK: Search engines

final class SearchParsingTests: XCTestCase {
    func testDuckDuckGoRedirectDecoding() {
        XCTAssertEqual(DuckDuckGoEngine.decodeRedirect("//duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.apple.com%2Fapple%2Dhomeview%2F&amp;rut=abc"),
                       "https://www.apple.com/apple-homeview/")
        XCTAssertEqual(DuckDuckGoEngine.decodeRedirect("https://example.com/direct"), "https://example.com/direct")
    }

    func testDuckDuckGoParsing() {
        guard case .results(let r) = DuckDuckGoEngine().parse(Fixtures.ddg, status: 200) else { return XCTFail() }
        XCTAssertEqual(r.count, 2)   // the ad is skipped
        XCTAssertEqual(r.first, SearchResult(title: "Apple HomeView - Apple", url: "https://www.apple.com/apple-homeview/",
                                             snippet: "Meet Apple HomeView — the home hub & more."))
        XCTAssertEqual(r.last?.url, "https://en.wikipedia.org/wiki/Apple_HomeView?a=1&b=2")
    }

    func testDuckDuckGoChallengeIsBlocked() {
        XCTAssertEqual(DuckDuckGoEngine().parse(Fixtures.ddgChallenge, status: 202), .blocked)
        XCTAssertEqual(DuckDuckGoEngine().parse(Fixtures.ddgChallenge, status: 200), .blocked)
    }

    func testBingParsingAndRedirectDecoding() {
        XCTAssertEqual(BingEngine.decodeRedirect("https://www.bing.com/ck/a?!&&p=1&u=a1aHR0cHM6Ly93d3cuYXBwbGUuY29tL2FwcGxlLWhvbWV2aWV3Lw&ntb=1"),
                       "https://www.apple.com/apple-homeview/")
        guard case .results(let r) = BingEngine().parse(Fixtures.bing, status: 200) else { return XCTFail() }
        XCTAssertEqual(r.count, 2)
        XCTAssertEqual(r.first, SearchResult(title: "Apple HomeView - Apple", url: "https://www.apple.com/apple-homeview/",
                                             snippet: "Apple HomeView puts your home — lights, cameras & more — in one place."))
        XCTAssertEqual(r.last?.url, "https://support.apple.com/homeview")
    }

    func testBraveParsing() {
        guard case .results(let r) = BraveEngine().parse(Fixtures.brave, status: 200) else { return XCTFail() }
        XCTAssertEqual(r.count, 2)
        XCTAssertEqual(r.first, SearchResult(title: "Apple HomeView - Apple", url: "https://www.apple.com/apple-homeview/",
                                             snippet: "The new Apple HomeView brings it all together."))
        XCTAssertEqual(r.last?.title, "HomeView review & verdict")
        XCTAssertEqual(r.last?.snippet, "A long look.")
    }

    func testQueryEncoding() {
        XCTAssertEqual(BingEngine().url(for: "c++ & go?").absoluteString, "https://www.bing.com/search?q=c%2B%2B%20%26%20go%3F&setlang=en")
    }
}

final class SearchFallbackTests: XCTestCase {
    func testDuckDuckGoChallengeFallsBackToBing() async {
        let client = FakeHTTP { url in
            switch url.host {
            case "html.duckduckgo.com": return html(Fixtures.ddgChallenge, url, status: 202)
            case "www.bing.com": return html(Fixtures.bing, url)
            default: return html(Fixtures.brave, url)
            }
        }
        let out = await WebSearcher(fetcher: fetcher(client)).search("apple homeview")
        XCTAssertTrue(out.hasPrefix("Web results for “apple homeview” (from Bing):"), out)
        XCTAssertTrue(out.contains("1. Apple HomeView - Apple\n   https://www.apple.com/apple-homeview/"), out)
        XCTAssertEqual(client.requests.map(\.url.host), ["html.duckduckgo.com", "www.bing.com"])
    }

    func testBraveIsTheLastResort() async {
        let client = FakeHTTP { url in
            switch url.host {
            case "search.brave.com": return html(Fixtures.brave, url)
            case "www.bing.com": throw WebError.network("offline")
            default: return html(Fixtures.ddgChallenge, url, status: 202)
            }
        }
        let out = await WebSearcher(fetcher: fetcher(client)).search("x")
        XCTAssertTrue(out.contains("(from Brave Search)"), out)
    }

    func testAllFailSaysSearchFailedNotNoResults() async {
        let client = FakeHTTP { url in
            if url.host == "www.bing.com" { throw WebError.timedOut(5) }
            if url.host == "search.brave.com" { return html("captcha", url, status: 429) }
            return html(Fixtures.ddgChallenge, url, status: 202)
        }
        let out = await WebSearcher(fetcher: fetcher(client)).search("apple homeview")
        XCTAssertTrue(out.hasPrefix("SEARCH FAILED"), out)
        XCTAssertTrue(out.contains("web_fetch"), out)
        XCTAssertTrue(out.contains("NOTHING about whether"), out)
        XCTAssertTrue(ToolStep(id: "1", toolName: "web_search", label: "x", result: out).failed)
        XCTAssertEqual(ActivityLog.outcome(of: out).result, "failed")
    }

    func testGenuinelyEmptyIsNotAFailure() async {
        let client = FakeHTTP { url in html("<html><body>nothing</body></html>", url) }
        let out = await WebSearcher(fetcher: fetcher(client)).search("zzqqxx")
        XCTAssertTrue(out.hasPrefix("No results for “zzqqxx”"), out)
        XCTAssertTrue(out.contains("doesn't prove"), out)
    }

    func testResultsAreCappedAtEight() async {
        let many = "<ol>" + (1...12).map { "<li class=\"b_algo\"><h2><a href=\"https://e\($0).example/\">R\($0)</a></h2><p>s</p></li>" }.joined() + "</ol>"
        let client = FakeHTTP { url in url.host == "www.bing.com" ? html(many, url) : html(Fixtures.ddgChallenge, url, status: 202) }
        let out = await WebSearcher(fetcher: fetcher(client)).search("q")
        XCTAssertTrue(out.contains("8. R8"), out)
        XCTAssertFalse(out.contains("9. R9"))
    }
}

// MARK: Wiring

@MainActor
final class WebToolWiringTests: XCTestCase {
    func testRegisteredAsSafeTools() {
        let defs = ToolRegistry.standard().definitions
        XCTAssertEqual(defs.first { $0.name == "web_search" }?.risk, .safe)
        XCTAssertEqual(defs.first { $0.name == "web_fetch" }?.risk, .safe)
    }

    func testReadableLabels() {
        XCTAssertEqual(ToolSummary.preview(tool: "web_search", arguments: #"{"query":"apple homeview"}"#), "Searched the web: apple homeview")
        XCTAssertEqual(ToolSummary.preview(tool: "web_fetch", arguments: #"{"url":"https://www.apple.com/apple-homeview/"}"#), "Opened apple.com/apple-homeview")
        XCTAssertEqual(ActivityLog.toolSummary(name: "web_search", argumentsJSON: #"{"query":"q"}"#), "q")
        XCTAssertEqual(ActivityLog.toolSummary(name: "web_fetch", argumentsJSON: #"{"url":"https://x.example"}"#), "https://x.example")
    }

    func testPromptGuidance() {
        let bot = Bot(name: "B", job: "")
        let p = SystemPromptBuilder.build(for: bot, toolNames: ["web_search", "web_fetch", "run_command"])
        XCTAssertTrue(p.contains("never scrape search engines"))
        XCTAssertTrue(p.contains("Never say something doesn't exist"))
        XCTAssertTrue(p.contains("pasted a URL"))
        XCTAssertFalse(SystemPromptBuilder.build(for: bot, toolNames: ["remember"]).contains("web_search"))
    }
}

final class ToolStepSettingsTests: XCTestCase {
    func testSettingsRoundTripAndDefault() throws {
        var s = AppSettings()
        XCTAssertEqual(s.maxToolSteps, 25)
        s.maxToolSteps = 50
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.maxToolSteps, 50)
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"model":"grok-4"}"#.utf8))
        XCTAssertEqual(old.maxToolSteps, 25)
        let silly = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"maxToolSteps":100000}"#.utf8))
        XCTAssertEqual(silly.maxToolSteps, 100)
        XCTAssertEqual(AppSettings.maxToolStepChoices, [10, 25, 50, 100])
    }
}
