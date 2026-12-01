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

    func json(_ request: URLRequest, _ platform: StudioPlatform) async throws -> [String: Any] {
        let reply = try await http.send(request)
        let text = String(decoding: reply.data.prefix(400), as: UTF8.self)
        guard (200..<300).contains(reply.status) else {
            throw StudioError.platform(platform, reply.status, Self.scrub(text))
        }
        guard let doc = try? JSONSerialization.jsonObject(with: reply.data) as? [String: Any] else {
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

    public func access(_ account: StudioAccount) async throws -> String {
        let item = account.credentialItem
        if let hit = cache[item], hit.until > now().addingTimeInterval(60) { return hit.token }
        guard let secret = vault.get(item) else { throw StudioError.notConnected(item) }
        let doc: [String: Any]
        switch account.platform {
        case .instagram, .facebook:
            return secret  // a Page token from a long-lived user token does not expire
        case .youtube:
            guard let c = vault.pair("google-oauth-client") else { throw StudioError.notConnected("google-oauth-client") }
            doc = try await net.json(.form(StudioAPI.googleToken, [("client_id", c.0), ("client_secret", c.1),
                                                                     ("refresh_token", secret),
                                                                     ("grant_type", "refresh_token")]), .youtube)
        case .tiktok:
            guard let c = vault.pair("tiktok-client") else { throw StudioError.notConnected("tiktok-client") }
            doc = try await net.json(.form(URL(string: StudioAPI.tiktok + "/oauth/token/")!,
                                           [("client_key", c.0), ("client_secret", c.1),
                                            ("grant_type", "refresh_token"), ("refresh_token", secret)]), .tiktok)
            if let next = doc["refresh_token"] as? String, !next.isEmpty { try vault.put(item, next) }
        case .pinterest:
            guard let c = vault.pair("pinterest-client") else { throw StudioError.notConnected("pinterest-client") }
            var r = URLRequest.form(URL(string: StudioAPI.pinterest + "/oauth/token")!,
                                    [("grant_type", "refresh_token"), ("refresh_token", secret)])
            r.setValue("Basic " + Data("\(c.0):\(c.1)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
            doc = try await net.json(r, .pinterest)
            if let next = doc["refresh_token"] as? String, !next.isEmpty { try vault.put(item, next) }
        }
        guard let token = doc["access_token"] as? String, !token.isEmpty else {
            throw StudioError.badAnswer("\(account.platform.name) gave no access token")
        }
        let life = (doc["expires_in"] as? Double) ?? (doc["expires_in"] as? Int).map(Double.init) ?? 3000
        cache[item] = (token, now().addingTimeInterval(life))
        return token
    }
}
