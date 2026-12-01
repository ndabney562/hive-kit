import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Reads one account's posts and numbers straight from its platform (ported from HiveMind insights.py: the same
/// endpoints, metric names and "missing" lists). Read-only: nothing here posts or edits.
public struct StudioReader: Sendable {
    public static let days = 28
    private let tokens: StudioTokens
    private let net: StudioNet
    private let now: @Sendable () -> Date

    public init(tokens: StudioTokens, http: any HTTPTransport = URLSessionTransport(),
                now: @escaping @Sendable () -> Date = Date.init) {
        self.tokens = tokens
        self.net = StudioNet(http: http)
        self.now = now
    }

    public func read(_ account: StudioAccount) async throws -> StudioReport {
        let tok = try await tokens.access(account)
        var report: StudioReport
        switch account.platform {
        case .youtube: report = try await youtube(account, tok)
        case .instagram: report = try await instagram(account, tok)
        case .facebook: report = try await facebook(account, tok)
        case .tiktok: report = try await tiktok(account, tok)
        case .pinterest: report = try await pinterest(account, tok)
        }
        report.posts.sort { $0.postedAt > $1.postedAt }
        return report
    }

    // MARK: YouTube

    private func youtube(_ a: StudioAccount, _ tok: String) async throws -> StudioReport {
        var r = StudioReport(account: a, readAt: now(), missing: a.platform.unavailable)
        let ch = try await net.get(StudioAPI.youtube + "/channels", [("part", "contentDetails,statistics"),
                                                                     ("id", a.ref)], bearer: tok, .youtube)
        guard let item = (ch["items"] as? [[String: Any]])?.first else { return r }
        r.followers = Self.number((item["statistics"] as? [String: Any])?["subscriberCount"])
        guard let uploads = ((item["contentDetails"] as? [String: Any])?["relatedPlaylists"] as? [String: Any])?["uploads"]
                as? String else { return r }
        let pl = try await net.get(StudioAPI.youtube + "/playlistItems", [("part", "snippet"), ("playlistId", uploads),
                                                                          ("maxResults", "50")], bearer: tok, .youtube)
        var posts: [String: StudioPostStats] = [:]
        var order: [String] = []
        for it in pl["items"] as? [[String: Any]] ?? [] {
            guard let s = it["snippet"] as? [String: Any],
                  let vid = (s["resourceId"] as? [String: Any])?["videoId"] as? String else { continue }
            posts[vid] = StudioPostStats(platform: .youtube, postID: vid, title: s["title"] as? String ?? "",
                                         postedAt: Self.date(s["publishedAt"]) ?? .distantPast,
                                         url: "https://youtu.be/" + vid,
                                         thumbnailURL: Self.youtubeThumb(s["thumbnails"]))
            order.append(vid)
        }
        if !order.isEmpty {  // lifetime counts
            let v = try await net.get(StudioAPI.youtube + "/videos", [("part", "statistics"),
                                                                     ("id", order.joined(separator: ","))],
                                      bearer: tok, .youtube)
            for it in v["items"] as? [[String: Any]] ?? [] {
                guard let id = it["id"] as? String, let st = it["statistics"] as? [String: Any] else { continue }
                for (k, m) in [("viewCount", "views"), ("likeCount", "likes"), ("commentCount", "comments")] {
                    if let n = Self.number(st[k]) { posts[id]?.metrics[m] = n }
                }
            }
        }
        // last 28 days, per video: how much of it people watch, shares, subscribers it brought
        let cal = Calendar(identifier: .gregorian)
        let end = cal.date(byAdding: .day, value: -1, to: now())!, start = cal.date(byAdding: .day, value: -Self.days, to: now())!
        let rep = try await net.get(StudioAPI.ytAnalytics, [
            ("ids", "channel==MINE"), ("startDate", Self.day(start)), ("endDate", Self.day(end)),
            ("dimensions", "video"), ("sort", "-views"), ("maxResults", "50"),
            ("metrics", "views,averageViewDuration,averageViewPercentage,shares,subscribersGained")], bearer: tok, .youtube)
        let cols = (rep["columnHeaders"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        let names = ["views": "views_28d", "averageViewDuration": "avg_view_s", "averageViewPercentage": "avg_view_pct",
                     "shares": "shares", "subscribersGained": "followers_gained"]
        for row in rep["rows"] as? [[Any]] ?? [] {
            guard let vid = row.first as? String, posts[vid] != nil else { continue }
            for (i, c) in cols.enumerated().dropFirst() where i < row.count {
                if let n = Self.number(row[i]) { posts[vid]?.metrics[names[c] ?? c] = n }
            }
        }
        r.posts = order.compactMap { posts[$0] }
        return r
    }

    /// The share of viewers still watching at 0%, 5%, ... 100% of one YouTube video (Analytics audienceWatchRatio).
    public func youtubeRetention(_ account: StudioAccount, video: String) async throws -> [Double] {
        let tok = try await tokens.access(account)
        let doc = try await net.get(StudioAPI.ytAnalytics, [
            ("ids", "channel==MINE"), ("startDate", "2005-01-01"), ("endDate", Self.day(now())),
            ("dimensions", "elapsedVideoTimeRatio"), ("metrics", "audienceWatchRatio"),
            ("filters", "video==" + video)], bearer: tok, .youtube)
        return (doc["rows"] as? [[Any]] ?? []).compactMap { $0.count > 1 ? Self.number($0[1]) : nil }
    }

    // MARK: Instagram and Facebook (Graph)

    private func instagram(_ a: StudioAccount, _ tok: String) async throws -> StudioReport {
        var r = StudioReport(account: a, readAt: now(), missing: a.platform.unavailable)
        let ig = a.lastPart
        let me = try await net.get(StudioAPI.graph + "/" + ig, [("fields", "followers_count"), ("access_token", tok)],
                                   .instagram)
        r.followers = Self.number(me["followers_count"])
        let media = try await net.get(StudioAPI.graph + "/\(ig)/media", [
            ("fields", "id,caption,timestamp,permalink,like_count,comments_count,thumbnail_url,media_url"), ("limit", "25"),
            ("access_token", tok)], .instagram)
        for m in media["data"] as? [[String: Any]] ?? [] {
            guard let id = m["id"] as? String else { continue }
            let thumb = (m["thumbnail_url"] as? String) ?? (m["media_url"] as? String)
            var p = StudioPostStats(platform: .instagram, postID: id, title: Self.firstLine(m["caption"]),
                                    postedAt: Self.date(m["timestamp"]) ?? .distantPast,
                                    url: m["permalink"] as? String ?? "", thumbnailURL: thumb)
            p.metrics["likes"] = Self.number(m["like_count"])
            p.metrics["comments"] = Self.number(m["comments_count"])
            let ins: [String: Any]
            do {
                ins = try await net.get(StudioAPI.graph + "/\(id)/insights", [
                    ("metric", "views,reach,likes,comments,shares,saved,total_interactions"), ("access_token", tok)],
                    .instagram)
            } catch StudioError.platform(_, 400, _) {  // 'views' still in development on some posts
                ins = try await net.get(StudioAPI.graph + "/\(id)/insights", [
                    ("metric", "reach,likes,comments,shares,saved"), ("access_token", tok)], .instagram)
                r.missing.append("views on one post")
            }
            for x in ins["data"] as? [[String: Any]] ?? [] {
                guard let name = x["name"] as? String,
                      let v = Self.number((x["values"] as? [[String: Any]])?.first?["value"]) else { continue }
                p.metrics[name == "saved" ? "saves" : name] = v
            }
            r.posts.append(p)
        }
        return r
    }

    private func facebook(_ a: StudioAccount, _ tok: String) async throws -> StudioReport {
        var r = StudioReport(account: a, readAt: now(), missing: a.platform.unavailable)
        let page = a.firstPart
        let me = try await net.get(StudioAPI.graph + "/" + page, [("fields", "followers_count"), ("access_token", tok)],
                                   .facebook)
        r.followers = Self.number(me["followers_count"])
        let reels = try await net.get(StudioAPI.graph + "/\(page)/video_reels", [
            ("fields", "id,description,created_time,permalink_url,picture"), ("limit", "25"), ("access_token", tok)], .facebook)
        let names = ["blue_reels_play_count": "plays", "fb_reels_total_plays": "total_plays",
                     "post_video_avg_time_watched": "avg_watch_ms", "post_video_view_time": "watch_ms"]
        for v in reels["data"] as? [[String: Any]] ?? [] {
            guard let id = v["id"] as? String else { continue }
            var p = StudioPostStats(platform: .facebook, postID: id, title: Self.firstLine(v["description"]),
                                    postedAt: Self.date(v["created_time"]) ?? .distantPast,
                                    url: Self.fbURL(v["permalink_url"] as? String),
                                    thumbnailURL: v["picture"] as? String)
            // post_impressions_unique (reach) is refused on reels since 2026 (seen 2026-12-01): never asked for
            let ins = try await net.get(StudioAPI.graph + "/\(id)/video_insights", [
                ("metric", names.keys.sorted().joined(separator: ",")), ("access_token", tok)], .facebook)
            for x in ins["data"] as? [[String: Any]] ?? [] {
                guard let name = x["name"] as? String,
                      let n = Self.number((x["values"] as? [[String: Any]])?.first?["value"]) else { continue }
                p.metrics[names[name] ?? name] = n
            }
            r.posts.append(p)
        }
        return r
    }

    // MARK: TikTok

    private func tiktok(_ a: StudioAccount, _ tok: String) async throws -> StudioReport {
        var r = StudioReport(account: a, readAt: now(), missing: a.platform.unavailable)
        var req = URLRequest(url: try net.url(StudioAPI.tiktok + "/video/list/", [
            ("fields", "id,title,create_time,share_url,cover_image_url,view_count,like_count,comment_count,share_count,duration")]))
        req.httpMethod = "POST"
        req.setValue("Bearer " + tok, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(#"{"max_count":20}"#.utf8)
        let doc = try await net.json(req, .tiktok)
        for v in (doc["data"] as? [String: Any])?["videos"] as? [[String: Any]] ?? [] {
            guard let id = (v["id"] as? String) ?? (v["id"] as? Int).map(String.init) else { continue }
            var p = StudioPostStats(platform: .tiktok, postID: id, title: v["title"] as? String ?? "",
                                    postedAt: Self.date(v["create_time"]) ?? .distantPast, url: v["share_url"] as? String ?? "",
                                    thumbnailURL: v["cover_image_url"] as? String)
            for (k, m) in [("view_count", "views"), ("like_count", "likes"), ("comment_count", "comments"),
                           ("share_count", "shares"), ("duration", "length_s")] {
                if let n = Self.number(v[k]) { p.metrics[m] = n }
            }
            r.posts.append(p)
        }
        do {
            let u = try await net.get(StudioAPI.tiktok + "/user/info/", [("fields", "open_id,follower_count")],
                                      bearer: tok, .tiktok)
            r.followers = Self.number(((u["data"] as? [String: Any])?["user"] as? [String: Any])?["follower_count"])
        } catch StudioError.platform {
            r.missing.append("followers (needs user.info.stats)")
        }
        return r
    }

    // MARK: Pinterest

    private func pinterest(_ a: StudioAccount, _ tok: String) async throws -> StudioReport {
        var r = StudioReport(account: a, readAt: now(), missing: a.platform.unavailable)
        let board = a.ref.contains("/") ? a.lastPart : ""
        let pins = try await net.get(StudioAPI.pinterest + (board.isEmpty ? "/pins" : "/boards/\(board)/pins"),
                                     [("page_size", "25")], bearer: tok, .pinterest)
        let cal = Calendar(identifier: .gregorian)
        let end = cal.date(byAdding: .day, value: -1, to: now())!, start = cal.date(byAdding: .day, value: -Self.days, to: now())!
        for pin in pins["items"] as? [[String: Any]] ?? [] {
            guard let id = pin["id"] as? String else { continue }
            var p = StudioPostStats(platform: .pinterest, postID: id, title: pin["title"] as? String ?? "",
                                    postedAt: Self.date(pin["created_at"]) ?? .distantPast,
                                    url: "https://www.pinterest.com/pin/\(id)/",
                                    thumbnailURL: Self.pinterestThumb(pin))
            let an = try await net.get(StudioAPI.pinterest + "/pins/\(id)/analytics", [
                ("start_date", Self.day(start)), ("end_date", Self.day(end)),
                ("metric_types", "IMPRESSION,SAVE,PIN_CLICK,OUTBOUND_CLICK")], bearer: tok, .pinterest)
            let total = ((an["all"] as? [String: Any])?["lifetime_metrics"] as? [String: Any])
                ?? ((an["all"] as? [String: Any])?["summary_metrics"] as? [String: Any]) ?? [:]
            for (k, v) in total { if let n = Self.number(v) { p.metrics[k.lowercased()] = n } }
            if total.isEmpty {
                for d in (an["all"] as? [String: Any])?["daily_metrics"] as? [[String: Any]] ?? [] {
                    if let s = d["data_status"] as? String, s != "READY" { continue }
                    for (k, v) in d["metrics"] as? [String: Any] ?? [:] {
                        if let n = Self.number(v) { p.metrics[k.lowercased(), default: 0] += n }
                    }
                }
            }
            r.posts.append(p)
        }
        return r
    }

    // MARK: helpers

    static func number(_ v: Any?) -> Double? {
        switch v {
        case let n as Double: n
        case let n as Int: Double(n)
        case let n as NSNumber: n.doubleValue
        case let s as String: Double(s)
        default: nil
        }
    }

    /// '2026-11-30T12:00:00Z', '2026-11-30T12:00:00+0000', '...+00:00', fractional seconds, or unix seconds.
    static func date(_ v: Any?) -> Date? {
        if let n = number(v), !(v is String && (v as! String).contains("-")) { return Date(timeIntervalSince1970: n) }
        guard var s = v as? String else { return nil }
        if s.count > 5, let i = s.index(s.endIndex, offsetBy: -5, limitedBy: s.startIndex),
           "+-".contains(s[i]), !s[s.index(s.endIndex, offsetBy: -3)...].hasPrefix(":") {
            s.insert(":", at: s.index(s.endIndex, offsetBy: -2))
        }
        let f = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        // Pinterest sends no zone ('2026-11-30T12:00:00'); the Mac reads those as UTC, so the phone does too.
        for text in [s, s + "Z"] {
            if let d = f.date(from: text) ?? fractional.date(from: text) { return d }
        }
        return nil
    }

    static func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "America/New_York")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    static func firstLine(_ v: Any?) -> String {
        let s = (v as? String ?? "").split(separator: "\n").first.map(String.init) ?? ""
        return String(s.prefix(120))
    }

    static func fbURL(_ s: String?) -> String {
        guard let s, !s.isEmpty else { return "" }
        return s.hasPrefix("http") ? s : "https://www.facebook.com" + s
    }

    static func youtubeThumb(_ v: Any?) -> String? {
        guard let map = v as? [String: Any] else { return nil }
        for key in ["maxres", "standard", "high", "medium", "default"] {
            if let url = (map[key] as? [String: Any])?["url"] as? String, let valid = StudioPostStats.validHTTPSURL(url) {
                return valid
            }
        }
        return nil
    }

    static func pinterestThumb(_ pin: [String: Any]) -> String? {
        guard let images = (pin["media"] as? [String: Any])?["images"] as? [String: Any] else { return nil }
        for key in ["600x", "400x300", "150x150"] {
            if let url = (images[key] as? [String: Any])?["url"] as? String, let valid = StudioPostStats.validHTTPSURL(url) {
                return valid
            }
        }
        for val in images.values {
            if let url = (val as? [String: Any])?["url"] as? String, let valid = StudioPostStats.validHTTPSURL(url) {
                return valid
            }
        }
        return nil
    }
}
