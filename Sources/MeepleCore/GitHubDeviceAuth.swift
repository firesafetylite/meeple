import Foundation

/// "Sign in with GitHub" for the GitHub MCP connector, using OAuth Device Flow.
///
/// Device Flow needs no redirect listener and no client secret, which is what makes it the right shape for
/// a desktop app: GitHub shows an 8-character code, the user approves it in their browser, and the app polls
/// until it gets a token. It also means one registered redirect URI covers every install.
///
/// Discovery is done properly rather than hardcoded, so the same code works for any MCP server that
/// advertises OAuth — GitHub's is just the first. See:
///   401 from the MCP endpoint -> resource_metadata -> authorization_servers -> AS metadata
public enum GitHubDeviceAuth {
    /// Meeple's registered OAuth App. Public by design: a native app ships its client id, and PKCE/Device
    /// Flow mean no secret is involved. Not a credential; do not treat it as one.
    public static let clientID = "Ov23liHiYCoXel6zRBgw"

    /// Scopes to ask for. `repo` is broad (read/write to repositories), so the consent screen will say so.
    /// Narrow this if the bots only need to read.
    public static let scopes = ["repo", "read:org", "read:user", "user:email"]

    public enum AuthError: LocalizedError, Equatable {
        case couldNotStart(String)
        case denied
        case expired
        case notConfigured
        case network(String)

        public var errorDescription: String? {
            switch self {
            case .couldNotStart(let why): return "Couldn't start the GitHub sign-in: \(why)"
            case .denied: return "Sign-in was cancelled on GitHub, so nothing was connected."
            case .expired: return "That sign-in code expired. Start again to get a new one."
            case .notConfigured: return "This build has no GitHub client id, so sign-in isn't available. Use a token instead."
            case .network(let why): return "Couldn't reach GitHub: \(why)"
            }
        }
    }

    /// What the user has to do, and what to poll with.
    public struct Challenge: Equatable, Sendable {
        /// The short code to show. GitHub formats it "ABCD-1234"; show it as-is.
        public let userCode: String
        /// Where the user types it.
        public let verificationURL: URL
        /// How long before the code stops working.
        public let expiresIn: Int
        /// Seconds GitHub wants between polls. Polling faster is an error.
        public let interval: Int
        let deviceCode: String
    }

    /// The endpoints, from discovery. Kept so a port or a different server doesn't need code changes.
    public struct Endpoints: Equatable, Sendable {
        public var deviceCode: URL
        public var token: URL
        /// The value sent as `resource`, binding the token to this audience (RFC 8707).
        public var resource: String
    }

    public static let gitHubEndpoints = Endpoints(
        deviceCode: URL(string: "https://github.com/login/device/code")!,
        token: URL(string: "https://github.com/login/oauth/access_token")!,
        resource: "https://api.githubcopilot.com/mcp/"
    )

    // MARK: - Steps

    /// Asks GitHub for a code to show the user.
    public static func start(using endpoints: Endpoints = gitHubEndpoints,
                             session: URLSession = .shared) async throws -> Challenge {
        guard !clientID.isEmpty else { throw AuthError.notConfigured }
        var form = [("client_id", clientID), ("scope", scopes.joined(separator: " "))]
        // Binding the token to the MCP endpoint's audience; GitHub accepts it and it's the spec's advice.
        form.append(("resource", endpoints.resource))
        var request = URLRequest(url: endpoints.deviceCode)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(Self.encode(form).utf8)

        let (data, response) = try await send(request, session)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw AuthError.couldNotStart(Self.message(data) ?? "GitHub answered \((response as? HTTPURLResponse)?.statusCode ?? 0).")
        }
        struct Reply: Decodable {
            let device_code: String
            let user_code: String
            let verification_uri: String
            let expires_in: Int
            let interval: Int?
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data),
              let url = URL(string: reply.verification_uri) else {
            throw AuthError.couldNotStart(Self.message(data) ?? "GitHub's answer didn't include a code.")
        }
        return Challenge(userCode: reply.user_code, verificationURL: url, expiresIn: reply.expires_in,
                         interval: max(reply.interval ?? 5, 5), deviceCode: reply.device_code)
    }

    /// Polls until the user approves, or the code expires. Returns the access token.
    ///
    /// `slow_down` from GitHub raises the interval, as the spec requires. `authorization_pending` is the
    /// normal path and is not an error.
    public static func waitForToken(_ challenge: Challenge, using endpoints: Endpoints = gitHubEndpoints,
                                    session: URLSession = .shared,
                                    sleep: @Sendable (Int) async -> Void = { try? await Task.sleep(for: .seconds($0)) })
        async throws -> String {
        var interval = challenge.interval
        let deadline = Date().addingTimeInterval(TimeInterval(challenge.expiresIn))
        while Date() < deadline {
            await sleep(interval)
            if Task.isCancelled { throw CancellationError() }
            var form = [("client_id", clientID), ("device_code", challenge.deviceCode),
                        ("grant_type", "urn:ietf:params:oauth:grant-type:device_code")]
            form.append(("resource", endpoints.resource))
            var request = URLRequest(url: endpoints.token)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.httpBody = Data(Self.encode(form).utf8)

            let (data, response) = try await send(request, session)
            guard let http = response as? HTTPURLResponse else { throw AuthError.network("unexpected response") }
            struct Reply: Decodable { let access_token: String?; let error: String? }
            let reply = try? JSONDecoder().decode(Reply.self, from: data)

            if (200..<300).contains(http.statusCode), let token = reply?.access_token, !token.isEmpty {
                return token
            }
            switch reply?.error {
            case "authorization_pending": continue           // the normal case: user hasn't clicked yet
            case "slow_down": interval += 5; continue        // GitHub wants a slower poll
            case "access_denied": throw AuthError.denied
            case "expired_token": throw AuthError.expired
            case let other?: throw AuthError.couldNotStart(Self.message(data) ?? other)
            case nil: throw AuthError.couldNotStart(Self.message(data) ?? "GitHub answered \(http.statusCode).")
            }
        }
        throw AuthError.expired
    }

    // MARK: - Helpers

    /// `application/x-www-form-urlencoded`. Keys are ours and need no escaping; only the values might.
    /// Escaping the keys too turned `client_id` into `client%5Fid`, which GitHub ignores.
    static func encode(_ pairs: [(String, String)]) -> String {
        // Unreserved characters per RFC 3986; everything else is percent-encoded. `.alphanumerics` alone
        // would also escape "-", ".", "_" and "~", which are legal unescaped.
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return pairs.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&")
    }

    private static func send(_ request: URLRequest, _ session: URLSession) async throws -> (Data, URLResponse) {
        do { return try await session.data(for: request) }
        catch { throw AuthError.network(error.localizedDescription) }
    }

    /// GitHub reports errors as `{"error": "...", "error_description": "..."}`.
    static func message(_ data: Data) -> String? {
        struct Reply: Decodable { let error: String?; let error_description: String? }
        guard let r = try? JSONDecoder().decode(Reply.self, from: data) else { return nil }
        return r.error_description ?? r.error
    }
}
