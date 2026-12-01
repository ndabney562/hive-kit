import Foundation

/// The platforms Studio reads. Design: docs/studio-phone.md.
public enum StudioPlatform: String, Codable, CaseIterable, Sendable {
    case youtube, tiktok, instagram, facebook, pinterest

    public var name: String {
        switch self {
        case .youtube: "YouTube"
        case .tiktok: "TikTok"
        case .instagram: "Instagram"
        case .facebook: "Facebook"
        case .pinterest: "Pinterest"
        }
    }

    /// What the platform does not share with apps, said once instead of shown as a blank (insights.py UNAVAILABLE).
    public var unavailable: [String] {
        switch self {
        case .youtube: ["impressions", "click-through rate"]
        case .facebook: ["reach"]
        case .tiktok: ["impressions", "watch time"]
        case .pinterest: ["views"]
        case .instagram: []
        }
    }
}

/// One connected account. `ref` is the Mac's remote ref: a YouTube channel id, a Facebook Page id, an Instagram
/// account as "page id/ig user id", a TikTok open id, or Pinterest "username/board id".
public struct StudioAccount: Codable, Hashable, Sendable, Identifiable {
    public var platform: StudioPlatform
    public var ref: String
    public var brand: String
    public var handle: String

    public init(platform: StudioPlatform, ref: String, brand: String, handle: String) {
        self.platform = platform
        self.ref = ref
        self.brand = brand
        self.handle = handle
    }

    public var id: String { platform.rawValue + ":" + ref }

    /// The vault item holding this account's credential (connections.credential_ref on the Mac).
    public var credentialItem: String {
        switch platform {
        case .youtube: "youtube-refresh:" + ref
        case .instagram, .facebook: "meta-page:" + firstPart
        case .tiktok: "tiktok-token:" + ref
        case .pinterest: "pinterest-token:" + firstPart
        }
    }

    var firstPart: String { String(ref.split(separator: "/").first ?? Substring(ref)) }
    var lastPart: String { String(ref.split(separator: "/").last ?? Substring(ref)) }
}

/// One post's numbers on one platform. Metric names are the platform's own words made plain ("views", "likes",
/// "avg_view_pct", "plays", ...); a metric the platform did not send is absent, never zero.
public struct StudioPostStats: Codable, Equatable, Sendable, Identifiable {
    public var platform: StudioPlatform
    public var postID: String
    public var title: String
    public var postedAt: Date
    public var url: String
    public var metrics: [String: Double]
    public var thumbnailURL: String?

    public init(platform: StudioPlatform, postID: String, title: String, postedAt: Date, url: String,
                metrics: [String: Double] = [:], thumbnailURL: String? = nil) {
        self.platform = platform
        self.postID = postID
        self.title = title
        self.postedAt = postedAt
        self.url = url
        self.metrics = metrics
        self.thumbnailURL = Self.validHTTPSURL(thumbnailURL)
    }

    public static func validHTTPSURL(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let parsed = URL(string: trimmed),
              parsed.scheme?.lowercased() == "https",
              let host = parsed.host, !host.isEmpty else { return nil }
        return parsed.absoluteString
    }

    public var id: String { platform.rawValue + ":" + postID }

    /// The number a post is ranked by on its platform.
    public var headline: Double? {
        metrics["views"] ?? metrics["plays"] ?? metrics["impression"]
    }
}

/// One account's read: its posts, follower count when shared, and what the platform would not give.
public struct StudioReport: Codable, Equatable, Sendable {
    public var account: StudioAccount
    public var readAt: Date
    public var followers: Double?
    public var posts: [StudioPostStats]
    public var missing: [String]

    public init(account: StudioAccount, readAt: Date, followers: Double? = nil, posts: [StudioPostStats] = [],
                missing: [String] = []) {
        self.account = account
        self.readAt = readAt
        self.followers = followers
        self.posts = posts
        self.missing = missing
    }
}

public enum StudioError: Error, Equatable, Sendable {
    /// No credential for the account: the vault item is named, never its value.
    case notConnected(String)
    /// The platform answered with an error status; `text` has tokens scrubbed.
    case platform(StudioPlatform, Int, String)
    case badAnswer(String)
    /// A rotated refresh token could not be saved (phone locked or Keychain busy); reconnect from the Mac.
    case vaultWriteFailed(String)
}

extension StudioError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notConnected(let item): "Not connected on this phone yet (\(item))."
        case .platform(let p, let status, let text): "\(p.name) said \(status): \(text)"
        case .badAnswer(let what): "Unexpected answer: \(what)"
        case .vaultWriteFailed: "Couldn't save the new sign-in on this phone. Send the accounts from the Mac again."
        }
    }
}
