import Foundation
import Network
@testable import MeepleCore

/// A tiny MCP server (Streamable HTTP, JSON replies) on 127.0.0.1 with a random port.
/// Used so connector tests exercise the real SDK client without touching any real service.
final class FakeMCPServer: @unchecked Sendable {
    struct Recorded {
        var method: String          // JSON-RPC method
        var headers: [String: String]   // lowercased names
        var body: String
    }

    struct FakeTool {
        var name: String
        var description: String = ""
        var readOnly: Bool? = nil
        var destructive: Bool? = nil
        var reply: String = "ok"
        var isError: Bool = false
        var delay: Duration = .zero
    }

    private let lock = NSLock()
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "FakeMCPServer")
    private var _requests: [Recorded] = []
    private var _tools: [FakeTool]
    private var _requiredToken: String?
    private var _httpStatus: Int?
    private var _listDelay: Duration = .zero
    private(set) var port: UInt16 = 0

    var requests: [Recorded] { lock.withLock { _requests } }
    var calls: [Recorded] { requests.filter { $0.method == "tools/call" } }
    var url: URL { URL(string: "http://127.0.0.1:\(port)/mcp")! }

    init(tools: [FakeTool], requiredToken: String? = nil) {
        _tools = tools
        _requiredToken = requiredToken
    }

    func setHTTPStatus(_ status: Int?) { lock.withLock { _httpStatus = status } }
    func setListDelay(_ d: Duration) { lock.withLock { _listDelay = d } }

    func start() async throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: params)
        listener = l
        l.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            // Only touched on the listener's serial queue.
            final class Once: @unchecked Sendable { var done = false }
            let once = Once()
            l.stateUpdateHandler = { state in
                guard !once.done else { return }
                switch state {
                case .ready: once.done = true; c.resume()
                case .failed(let e): once.done = true; c.resume(throwing: e)
                default: break
                }
            }
            l.start(queue: queue)
        }
        port = l.port?.rawValue ?? 0
    }

    func stop() { listener?.cancel() }

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let request = Self.parse(buf) {
                Task { await self.respond(conn, request) }
            } else if done || error != nil {
                conn.cancel()
            } else {
                self.receive(conn, buffer: buf)
            }
        }
    }

    /// Returns (method line, headers, body) once a full request has arrived.
    static func parse(_ data: Data) -> (String, [String: String], Data)? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst()
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let body = data[end.upperBound...]
        guard body.count >= length else { return nil }
        return (first, headers, Data(body.prefix(length)))
    }

    private func respond(_ conn: NWConnection, _ request: (String, [String: String], Data)) async {
        let (line, headers, body) = request
        guard line.hasPrefix("POST") else { send(conn, status: 405, json: nil); return }
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let method = json["method"] as? String ?? ""
        let (required, forced, listDelay, tools) = lock.withLock { (_requiredToken, _httpStatus, _listDelay, _tools) }
        lock.withLock { _requests.append(Recorded(method: method, headers: headers, body: String(decoding: body, as: UTF8.self))) }
        if let forced { send(conn, status: forced, json: nil); return }
        if let required, headers["authorization"] != "Bearer \(required)" { send(conn, status: 401, json: nil); return }
        guard let id = json["id"] else { send(conn, status: 202, json: nil); return }   // notification
        let params = json["params"] as? [String: Any] ?? [:]
        var result: [String: Any]
        switch method {
        case "initialize":
            result = ["protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                      "capabilities": ["tools": [String: Any]()],
                      "serverInfo": ["name": "fake", "version": "1.0"]]
        case "tools/list":
            if listDelay > .zero { try? await Task.sleep(for: listDelay) }
            result = ["tools": tools.map { t -> [String: Any] in
                var annotations: [String: Any] = [:]
                if let r = t.readOnly { annotations["readOnlyHint"] = r }
                if let d = t.destructive { annotations["destructiveHint"] = d }
                return ["name": t.name, "description": t.description,
                        "inputSchema": ["type": "object", "properties": ["q": ["type": "string"]]],
                        "annotations": annotations]
            }]
        case "tools/call":
            let name = params["name"] as? String ?? ""
            guard let t = tools.first(where: { $0.name == name }) else {
                send(conn, status: 200, json: ["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "Unknown tool"]]); return
            }
            if t.delay > .zero { try? await Task.sleep(for: t.delay) }
            result = ["content": [["type": "text", "text": t.reply]], "isError": t.isError]
        default:
            send(conn, status: 200, json: ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]]); return
        }
        send(conn, status: 200, json: ["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func send(_ conn: NWConnection, status: Int, json: [String: Any]?) {
        let body = json.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        var head = "HTTP/1.1 \(status) X\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if json != nil { head += "Content-Type: application/json\r\n" }
        head += "\r\n"
        conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in conn.cancel() })
    }
}
