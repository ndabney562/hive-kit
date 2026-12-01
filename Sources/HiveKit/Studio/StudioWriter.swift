import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The one change Studio makes on a platform: a YouTube title (and description) that Noah applies from Optimize.
/// TikTok, Instagram and Facebook let no app edit a posted caption, so those are copied for him to paste.
public struct StudioWriter: Sendable {
    private let tokens: StudioTokens
    private let net: StudioNet

    public init(tokens: StudioTokens, http: any HTTPTransport = URLSessionTransport()) {
        self.tokens = tokens
        self.net = StudioNet(http: http)
    }

    /// YouTube's own limits: up to 100 characters, no angle brackets.
    public static func titleProblem(_ title: String) -> String? {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return "The title is empty." }
        if t.count > 100 { return "YouTube titles stop at 100 characters (this one has \(t.count))." }
        if t.contains("<") || t.contains(">") { return "YouTube titles can't contain < or >." }
        return nil
    }

    /// videos.update replaces the whole snippet, so the current one is read first and only the title (and the
    /// description, when given) change; tags, category and languages are sent back as they were.
    public func setYouTubeTitle(_ account: StudioAccount, video: String, title: String,
                                description: String? = nil) async throws {
        guard account.platform == .youtube else { throw StudioError.badAnswer("not a YouTube account") }
        if let problem = Self.titleProblem(title) { throw StudioError.badAnswer(problem) }
        let tok = try await tokens.access(account)
        let doc = try await net.get(StudioAPI.youtube + "/videos", [("part", "snippet"), ("id", video)], bearer: tok, .youtube)
        guard let old = (doc["items"] as? [[String: Any]])?.first?["snippet"] as? [String: Any] else {
            throw StudioError.badAnswer("YouTube has no video \(video) on this channel")
        }
        var snippet: [String: Any] = ["title": title.trimmingCharacters(in: .whitespacesAndNewlines),
                                      "categoryId": old["categoryId"] as? String ?? "27"]
        for key in ["description", "tags", "defaultLanguage", "defaultAudioLanguage"] {
            if let v = old[key] { snippet[key] = v }
        }
        if let description { snippet["description"] = description }
        var r = URLRequest(url: try net.url(StudioAPI.youtube + "/videos", [("part", "snippet")]), timeoutInterval: 30)
        r.httpMethod = "PUT"
        r.setValue("Bearer " + tok, forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["id": video, "snippet": snippet])
        _ = try await net.json(r, .youtube)
    }
}
