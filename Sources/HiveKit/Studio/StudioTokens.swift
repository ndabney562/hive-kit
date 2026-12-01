import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The platforms' addresses (HiveMind netapi.py; Graph v25.0 is supported until 2028-07-29).
enum StudioAPI {
    static let googleToken = URL(string: "https://oauth2.googleapis.com/token")!
    static let youtube = "https://www.googleapis.com/youtube/v3"
    static let ytAnalytics = "https://youtubeanalytics.googleapis.com/v2/reports"
    static let graph = "https://graph.facebook.com/v25.0"
    static let tiktok = "https://open.tiktokapis.com/v2"
    static let pinterest = "https://api.pinterest.com/v5"
    static let suggest = "https://suggestqueries.google.com/complete/search"
}

/// Small JSON calls shared by the Studio parts. Errors never carry a token.
struct StudioNet: Sendable {
    let http: any HTTPTransport

    func url(_ base: String, _ query: [(String, String)]) throws -> URL {
        guard var c = URLComponents(string: base) else { throw StudioError.badAnswer("bad address") }
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        guard let u = c.url else { throw StudioError.badAnswer("bad address") }
        return u
    }

    func data(_ request: URLRequest, _ platform: StudioPlatform) async throws -> Data {
        // A transport error carries the failing URL, and Graph puts the token in the query: never pass it on.
        let reply: HTTPReply
        do { reply = try await http.send(request) } catch {
            throw StudioError.badAnswer("\(platform.name) could not be reached")
        }
        let text = String(decoding: reply.data.prefix(400), as: UTF8.self)
        guard (200..<300).contains(reply.status) else {
            throw StudioError.platform(platform, reply.status, Self.scrub(text))
        }
        return reply.data
    }

    func json(_ request: URLRequest, _ platform: StudioPlatform) async throws -> [String: Any] {
        let raw = try await data(request, platform)
        guard let doc = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            throw StudioError.badAnswer("\(platform.name) sent something other than JSON")
        }
        return doc
    }

    func get(_ base: String, _ query: [(String, String)] = [], bearer: String? = nil,
             _ platform: StudioPlatform) async throws -> [String: Any] {
        var r = URLRequest(url: try url(base, query), timeoutInterval: 30)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bearer { r.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }
        return try await json(r, platform)
    }

    /// Token-shaped values after a token word become "***" (netapi.scrub on the Mac).
    static func scrub(_ text: String) -> String {
        let pattern = #"(access_token|refresh_token|client_secret|code|Bearer)([=: "']+)[A-Za-z0-9._~+/!|:-]{6,}"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return re.stringByReplacingMatches(in: text, range: range, withTemplate: "$1$2***")
    }
}

/// Short-lived access tokens from the stored refresh tokens: the same calls as `connections.token` on the Mac.
/// TikTok and Pinterest return a new refresh token on each refresh and the old one stops working, so the new one is
/// written back at once (docs/studio-phone.md: the phone owns those refreshes).
public actor StudioTokens {
    private let vault: any StudioVault
    private let net: StudioNet
    private let now: @Sendable () -> Date
    private var cache: [String: (token: String, until: Date)] = [:]

    public init(vault: any StudioVault, http: any HTTPTransport = URLSessionTransport(),
                now: @escaping @Sendable () -> Date = Date.init) {
        self.vault = vault
        self.net = StudioNet(http: http)
        self.now = now
    }

    private var inflight: [String: Task<String, Error>] = [:]

    /// One refresh per account at a time: a second caller waits for the first, so a rotated TikTok or Pinterest
    /// refresh token is never sent twice (sending the dead one can lock the account out).
    public func access(_ account: StudioAccount) async throws -> String {
        let item = account.credentialItem
        if let hit = cache[item], hit.until > now().addingTimeInterval(60) { return hit.token }
        if let running = inflight[item] { return try await running.value }
        let task = Task { try await self.refresh(account) }
        inflight[item] = task
        defer { inflight[item] = nil }
        return try await task.value
    }

    /// Caches the access token first, then saves the rotated refresh token (one retry). If saving fails the
    /// access token still works this session, and the error says the phone must be reconnected from the Mac.
    private func keep(_ item: String, rotated next: String?, token: String, life: Double) throws {
        cache[item] = (token, now().addingTimeInterval(life))
        guard let next, !next.isEmpty else { return }
        do { try vault.put(item, next) } catch {
            do { try vault.put(item, next) } catch { throw StudioError.vaultWriteFailed(item) }
        }
    }

    private func refresh(_ account: StudioAccount) async throws -> String {
        let item = account.credentialItem
        guard let secret = vault.get(item) else { throw StudioError.notConnected(item) }
        let raw: Data
        switch account.platform {
        case .instagram, .facebook:
            return secret  // a Page token from a long-lived user token does not expire
        case .youtube:
            guard let c = vault.pair("google-oauth-client") else { throw StudioError.notConnected("google-oauth-client") }
            raw = try await net.data(.form(StudioAPI.googleToken, [("client_id", c.0), ("client_secret", c.1),
                                                                   ("refresh_token", secret),
                                                                   ("grant_type", "refresh_token")]), .youtube)
        case .tiktok:
            guard let c = vault.pair("tiktok-client") else { throw StudioError.notConnected("tiktok-client") }
            raw = try await net.data(.form(URL(string: StudioAPI.tiktok + "/oauth/token/")!,
                                           [("client_key", c.0), ("client_secret", c.1),
                                            ("grant_type", "refresh_token"), ("refresh_token", secret)]), .tiktok)
        case .pinterest:
            guard let c = vault.pair("pinterest-client") else { throw StudioError.notConnected("pinterest-client") }
            var r = URLRequest.form(URL(string: StudioAPI.pinterest + "/oauth/token")!,
                                    [("grant_type", "refresh_token"), ("refresh_token", secret)])
            r.setValue("Basic " + Data("\(c.0):\(c.1)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
            raw = try await net.data(r, .pinterest)
        }
        guard let doc = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            throw StudioError.badAnswer("\(account.platform.name) sent something other than JSON")
        }
        guard let token = doc["access_token"] as? String, !token.isEmpty else {
            throw StudioError.badAnswer("\(account.platform.name) gave no access token")
        }
        let life = (doc["expires_in"] as? Double) ?? (doc["expires_in"] as? Int).map(Double.init) ?? 3000
        let rotates = account.platform == .tiktok || account.platform == .pinterest
        try keep(item, rotated: rotates ? doc["refresh_token"] as? String : nil, token: token, life: life)
        return token
    }
}
