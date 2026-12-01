import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A search phrase people type, with its place in the platform's own suggestion list (1 = most popular). Free
/// suggestion lists give an order, not monthly counts, so no count is shown (docs/studio-phone.md).
public struct StudioKeyword: Codable, Equatable, Sendable, Identifiable {
    public var phrase: String
    public var rank: Int
    public init(phrase: String, rank: Int) {
        self.phrase = phrase
        self.rank = rank
    }
    public var id: String { phrase }
}

/// A title or caption's score out of 100, with each reason so the screen can say why.
public struct StudioSEOScore: Equatable, Sendable {
    public var value: Int
    public var reasons: [String]
}

/// Automatic SEO: keyword ideas, a score, and a rewrite. Runs on the phone for $0: suggestions come from YouTube's
/// public search suggestions, the rewrite from `HiveAI` (Apple's on-device model first).
public struct StudioSEO: Sendable {
    private let net: StudioNet

    public init(http: any HTTPTransport = URLSessionTransport()) {
        self.net = StudioNet(http: http)
    }

    /// What people search that starts with `topic`, most popular first. YouTube's list for YouTube, Google's for the
    /// rest (TikTok and Instagram have no public search list).
    public func keywords(_ topic: String, for platform: StudioPlatform) async throws -> [StudioKeyword] {
        var q: [(String, String)] = [("client", "firefox"), ("hl", "en"), ("q", topic.lowercased())]
        if platform == .youtube { q += [("ds", "yt")] }
        var r = URLRequest(url: try net.url(StudioAPI.suggest, q), timeoutInterval: 15)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        let reply = try await net.http.send(r)
        guard (200..<300).contains(reply.status),
              let arr = try? JSONSerialization.jsonObject(with: reply.data) as? [Any],
              arr.count > 1, let list = arr[1] as? [String] else { return [] }
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }.prefix(8).enumerated()
            .map { StudioKeyword(phrase: $0.element, rank: $0.offset + 1) }
    }

    /// Length the platform shows before cutting, and hashtags that help.
    static func rules(_ p: StudioPlatform) -> (length: ClosedRange<Int>, tags: ClosedRange<Int>) {
        switch p {
        case .youtube: (40...70, 0...3)
        case .tiktok: (60...150, 3...5)
        case .instagram: (80...200, 3...6)
        case .facebook: (40...150, 0...3)
        case .pinterest: (40...100, 0...2)
        }
    }

    public static func score(_ text: String, for platform: StudioPlatform, keywords: [StudioKeyword]) -> StudioSEOScore {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = t.lowercased()
        let rule = rules(platform)
        var value = 0
        var why: [String] = []
        if let best = keywords.sorted(by: { $0.rank < $1.rank }).first(where: { Self.covers(lower, $0.phrase) }) {
            value += 35
            if best.rank <= 3 { value += 10 } else { why.append("Use a more searched phrase (top 3)") }
            let words = lower.split(separator: " ").prefix(6).joined(separator: " ")
            if Self.covers(words, best.phrase) { value += 10 } else { why.append("Put \"\(best.phrase)\" near the start") }
        } else if !keywords.isEmpty {
            why.append("Add a searched phrase, like \"\(keywords[0].phrase)\"")
        }
        if rule.length.contains(t.count) { value += 20 } else {
            why.append(t.count < rule.length.lowerBound ? "Too short for \(platform.name) (\(t.count) letters)"
                                                         : "Gets cut off on \(platform.name) (\(t.count) letters)")
        }
        let tags = t.split(whereSeparator: \.isWhitespace).filter { $0.hasPrefix("#") && $0.count > 1 }.count
        if rule.tags.contains(tags) { value += 15 } else {
            why.append(tags < rule.tags.lowerBound ? "Add \(rule.tags.lowerBound - tags) more hashtags"
                                                   : "Use at most \(rule.tags.upperBound) hashtags")
        }
        let letters = t.filter(\.isLetter)
        if !letters.isEmpty, letters.filter(\.isUppercase).count * 2 < letters.count { value += 5 } else {
            why.append("Too many capital letters")
        }
        if lower.contains("?") || ["why", "how", "what", "secret", "never", "real"].contains(where: { lower.contains($0) }) {
            value += 5
        } else {
            why.append("Add a reason to watch (why, how, a question)")
        }
        return StudioSEOScore(value: min(value, 100), reasons: why)
    }

    /// Every word of the phrase appears in the text (any order).
    static func covers(_ text: String, _ phrase: String) -> Bool {
        phrase.lowercased().split(separator: " ").allSatisfy { text.contains($0) }
    }

    /// A rewrite with the best keyword, in the platform's length. nil when no model can answer; the screen then keeps
    /// the score and keyword ideas only.
    public static func rewrite(_ text: String, for platform: StudioPlatform, keywords: [StudioKeyword],
                               ai: HiveAI) async -> String? {
        let rule = rules(platform)
        let field = platform == .youtube ? "title" : "caption"
        let kw = keywords.prefix(3).map(\.phrase).joined(separator: "; ")
        let prompt = """
        Rewrite this \(platform.name) \(field) for search. Current: "\(text)".
        Most searched phrases, best first: \(kw).
        Use the first phrase near the start, \(rule.length.lowerBound)-\(rule.length.upperBound) characters, \
        \(rule.tags.upperBound == 0 ? "no hashtags" : "\(rule.tags.lowerBound)-\(rule.tags.upperBound) hashtags at the end"), \
        true to the video, no clickbait claims. Answer with the \(field) only.
        """
        guard case .answer(let out, engine: _) = await ai.answer(prompt, instructions: "You write short social media \(field)s.")
        else { return nil }
        let line = out.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
        return line.isEmpty ? nil : line
    }
}
