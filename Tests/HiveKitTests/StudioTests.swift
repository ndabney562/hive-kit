import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import HiveKit

// Made-up ids and tokens only: the repo is public.
private let ytAccount = StudioAccount(platform: .youtube, ref: "UCtest", brand: "Test Brand", handle: "@test")
private let ttAccount = StudioAccount(platform: .tiktok, ref: "open-1", brand: "Test Brand", handle: "test")
private let fbAccount = StudioAccount(platform: .facebook, ref: "page-1", brand: "Test Brand", handle: "Test")
private let igAccount = StudioAccount(platform: .instagram, ref: "page-1/ig-1", brand: "Test Brand", handle: "test")
private let fixedNow = Date(timeIntervalSince1970: 1_796_000_000)

/// Answers by URL path (and query) so a reader's calls can come in any order.
private func routed(_ table: [String: Any]) -> StubTransport {
    nonisolated(unsafe) let routes = table  // read-only after this point
    return StubTransport { r in
        let path = r.url!.path
        let key = routes.keys.sorted { $0.count > $1.count }.first { path.hasSuffix($0) || (r.url!.absoluteString).contains($0) }
        guard let key else { return HTTPReply(status: 404, data: Data("no route \(path)".utf8)) }
        if let status = routes[key] as? Int { return HTTPReply(status: status, data: Data(#"{"error":"x"}"#.utf8)) }
        return HTTPReply(status: 200, data: try JSONSerialization.data(withJSONObject: routes[key]!))
    }
}

@Suite struct StudioTokensTests {
    @Test func youtubeRefreshesOnceThenCaches() async throws {
        let vault = MemoryStudioVault(["google-oauth-client": "cid|csecret", "youtube-refresh:UCtest": "r1"])
        let stub = StubTransport(script: [["access_token": "a1", "expires_in": 3600]])
        let tokens = StudioTokens(vault: vault, http: stub, now: { fixedNow })
        #expect(try await tokens.access(ytAccount) == "a1")
        #expect(try await tokens.access(ytAccount) == "a1")
        #expect(stub.requests.count == 1)
        #expect(stub.form(0) == ["client_id": "cid", "client_secret": "csecret", "refresh_token": "r1",
                                 "grant_type": "refresh_token"])
    }

    @Test func tiktokWritesTheRotatedRefreshTokenBack() async throws {
        let vault = MemoryStudioVault(["tiktok-client": "key|sec", "tiktok-token:open-1": "rft.old!1.va"])
        let stub = StubTransport(script: [["access_token": "act.1", "refresh_token": "rft.new!2.va", "expires_in": 86400]])
        let tokens = StudioTokens(vault: vault, http: stub, now: { fixedNow })
        #expect(try await tokens.access(ttAccount) == "act.1")
        #expect(vault.get("tiktok-token:open-1") == "rft.new!2.va")
        #expect(stub.form(0)["client_key"] == "key")
        #expect(stub.form(0)["refresh_token"] == "rft.old!1.va")
    }

    @Test func concurrentCallsShareOneTikTokRefresh() async throws {
        let vault = MemoryStudioVault(["tiktok-client": "key|sec", "tiktok-token:open-1": "rft.old!1.va"])
        let stub = StubTransport(script: [["access_token": "act.1", "refresh_token": "rft.new!2.va", "expires_in": 86400]])
        let tokens = StudioTokens(vault: vault, http: stub, now: { fixedNow })
        async let a = tokens.access(ttAccount)
        async let b = tokens.access(ttAccount)
        async let c = tokens.access(ttAccount)
        #expect(try await [a, b, c] == ["act.1", "act.1", "act.1"])
        #expect(stub.requests.count == 1)
    }

    @Test func failedRotationSaveStillCachesAndSaysSo() async throws {
        struct LockedVault: StudioVault {
            let inner = MemoryStudioVault(["tiktok-client": "key|sec", "tiktok-token:open-1": "rft.old!1.va"])
            func get(_ item: String) -> String? { inner.get(item) }
            func put(_ item: String, _ value: String) throws { throw StudioError.badAnswer("locked") }
        }
        let stub = StubTransport(script: [["access_token": "act.1", "refresh_token": "rft.new!2.va", "expires_in": 86400]])
        let tokens = StudioTokens(vault: LockedVault(), http: stub, now: { fixedNow })
        await #expect(throws: StudioError.vaultWriteFailed("tiktok-token:open-1")) { try await tokens.access(ttAccount) }
        #expect(try await tokens.access(ttAccount) == "act.1")  // usable for this session, no second refresh
        #expect(stub.requests.count == 1)
    }

    @Test func transportErrorsDropTheURL() async {
        struct Down: Error, CustomStringConvertible { var description: String { "https://x?access_token=EAAsecret" } }
        let stub = StubTransport { _ in throw Down() }
        let tokens = StudioTokens(vault: MemoryStudioVault(["meta-page:page-1": "EAAsecret"]), http: stub)
        let r = StudioReader(tokens: tokens, http: stub)
        do { _ = try await r.read(fbAccount); Issue.record("expected an error") } catch {
            #expect(!"\(error)".contains("EAAsecret"))
        }
    }

    @Test func metaPageTokenIsUsedAsIs() async throws {
        let vault = MemoryStudioVault(["meta-page:page-1": "EAApage"])
        let stub = StubTransport(script: [])
        let tokens = StudioTokens(vault: vault, http: stub)
        #expect(try await tokens.access(igAccount) == "EAApage")
        #expect(try await tokens.access(fbAccount) == "EAApage")
        #expect(stub.requests.isEmpty)
    }

    @Test func missingCredentialNamesTheItemOnly() async {
        let tokens = StudioTokens(vault: MemoryStudioVault(), http: StubTransport(script: []))
        await #expect(throws: StudioError.notConnected("youtube-refresh:UCtest")) { try await tokens.access(ytAccount) }
    }

    @Test func platformErrorsAreScrubbed() async {
        let vault = MemoryStudioVault(["google-oauth-client": "cid|csecret", "youtube-refresh:UCtest": "r1"])
        let stub = StubTransport { _ in HTTPReply(status: 400, data: Data(#"{"refresh_token": "abcdef123456"}"#.utf8)) }
        let tokens = StudioTokens(vault: vault, http: stub)
        do {
            _ = try await tokens.access(ytAccount)
            Issue.record("expected an error")
        } catch let StudioError.platform(_, status, text) {
            #expect(status == 400)
            #expect(!text.contains("abcdef123456"))
        } catch {
            Issue.record("wrong error \(error)")
        }
    }
}

@Suite struct StudioReaderTests {
    func reader(_ vault: MemoryStudioVault, _ stub: StubTransport) -> StudioReader {
        StudioReader(tokens: StudioTokens(vault: vault, http: stub, now: { fixedNow }), http: stub, now: { fixedNow })
    }

    @Test func youtubeMergesLifetimeAndAnalyticsNumbers() async throws {
        let stub = routed([
            "/token": ["access_token": "a1", "expires_in": 3600],
            "/channels": ["items": [["statistics": ["subscriberCount": "888"],
                                     "contentDetails": ["relatedPlaylists": ["uploads": "UUtest"]]]]],
            "/playlistItems": ["items": [
                ["snippet": ["title": "Why an octopus has three hearts", "publishedAt": "2026-11-28T15:00:00Z",
                             "resourceId": ["videoId": "v1"]]],
                ["snippet": ["title": "Older", "publishedAt": "2026-11-20T15:00:00Z", "resourceId": ["videoId": "v2"]]]]],
            "/videos": ["items": [["id": "v1", "statistics": ["viewCount": "21400", "likeCount": "1180", "commentCount": "94"]]]],
            "/v2/reports": ["columnHeaders": [["name": "video"], ["name": "views"], ["name": "averageViewPercentage"],
                                              ["name": "subscribersGained"]],
                            "rows": [["v1", 20000, 78.2, 58], ["not-ours", 5, 1, 0]]],
        ])
        let vault = MemoryStudioVault(["google-oauth-client": "c|s", "youtube-refresh:UCtest": "r"])
        let r = try await reader(vault, stub).read(ytAccount)
        #expect(r.followers == 888)
        #expect(r.posts.map(\.postID) == ["v1", "v2"])
        #expect(r.posts[0].metrics == ["views": 21400, "likes": 1180, "comments": 94, "views_28d": 20000,
                                       "avg_view_pct": 78.2, "followers_gained": 58])
        #expect(r.posts[0].url == "https://youtu.be/v1")
        #expect(r.missing == ["impressions", "click-through rate"])
        let analytics = stub.requests.first { $0.url!.path.hasSuffix("/v2/reports") }!
        #expect(analytics.value(forHTTPHeaderField: "Authorization") == "Bearer a1")
    }

    @Test func tiktokReadsVideosAndFollowers() async throws {
        let stub = routed([
            "/oauth/token/": ["access_token": "act", "refresh_token": "rft.n!1.va"],
            "/video/list/": ["data": ["videos": [["id": "7001", "title": "Honey never spoils", "create_time": 1_795_900_000,
                                                 "share_url": "https://t/7001", "view_count": 8100, "like_count": 640,
                                                 "comment_count": 31, "share_count": 88, "duration": 41]]]],
            "/user/info/": ["data": ["user": ["follower_count": 214]]],
        ])
        let vault = MemoryStudioVault(["tiktok-client": "k|s", "tiktok-token:open-1": "rft.o!1.va"])
        let r = try await reader(vault, stub).read(ttAccount)
        #expect(r.followers == 214)
        #expect(r.posts.first?.metrics["views"] == 8100)
        #expect(r.posts.first?.metrics["shares"] == 88)
        let list = try #require(stub.requests.first { $0.url!.absoluteString.contains("/video/list/") })
        #expect(list.httpMethod == "POST")
    }

    @Test func facebookNeverAsksForReelReach() async throws {
        let stub = routed([
            "/page-1/video_reels": ["data": [["id": "r1", "description": "Mars sunsets\nmore", "created_time": "2026-11-16T12:00:00+0000",
                                              "permalink_url": "/reel/r1"]]],
            "/r1/video_insights": ["data": [["name": "blue_reels_play_count", "values": [["value": 640]]],
                                            ["name": "post_video_avg_time_watched", "values": [["value": 14000]]]]],
            "/page-1": ["followers_count": 96],
        ])
        let r = try await reader(MemoryStudioVault(["meta-page:page-1": "EAA"]), stub).read(fbAccount)
        #expect(r.followers == 96)
        #expect(r.posts.first?.title == "Mars sunsets")
        #expect(r.posts.first?.url == "https://www.facebook.com/reel/r1")
        #expect(r.posts.first?.metrics == ["plays": 640, "avg_watch_ms": 14000])
        #expect(r.missing == ["reach"])
        let asked = stub.requests.map(\.url!.absoluteString).joined()
        #expect(!asked.contains("post_impressions_unique"))
        #expect(asked.contains("fb_reels_total_plays"))
    }

    @Test func instagramFallsBackWhenViewsIsRefused() async throws {
        let stub = StubTransport { r in
            let u = r.url!.absoluteString
            if u.contains("/ig-1/media") {
                return HTTPReply(status: 200, data: try JSONSerialization.data(withJSONObject: ["data": [
                    ["id": "m1", "caption": "Honey #facts", "timestamp": "2026-11-22T10:00:00+0000", "permalink": "https://ig/m1"]]]))
            }
            if u.contains("/m1/insights") && u.contains("views") { return HTTPReply(status: 400, data: Data("{}".utf8)) }
            if u.contains("/m1/insights") {
                return HTTPReply(status: 200, data: try JSONSerialization.data(withJSONObject: ["data": [
                    ["name": "reach", "values": [["value": 1900]]], ["name": "saved", "values": [["value": 64]]]]]))
            }
            return HTTPReply(status: 200, data: try JSONSerialization.data(withJSONObject: ["followers_count": 312]))
        }
        let r = try await reader(MemoryStudioVault(["meta-page:page-1": "EAA"]), stub).read(igAccount)
        #expect(r.followers == 312)
        #expect(r.posts.first?.metrics["reach"] == 1900)
        #expect(r.posts.first?.metrics["saves"] == 64)
        #expect(r.missing == ["views on one post"])
    }

    @Test func datesInEveryPlatformShape() {
        let want = Date(timeIntervalSince1970: 1_796_126_400)  // 2026-12-01T12:00:00Z
        for s in ["2026-12-01T12:00:00Z", "2026-12-01T12:00:00+0000", "2026-12-01T12:00:00+00:00",
                  "2026-12-01T07:00:00-0500", "2026-12-01T12:00:00.000Z", "2026-12-01T12:00:00"] as [Any]
                    + [1_796_126_400] {
            #expect(StudioReader.date(s) == want, "\(s)")
        }
    }

    @Test func extractsValidatedThumbnailsAcrossAllFivePlatformsAndDecodesLegacyJSON() async throws {
        #expect(StudioPostStats.validHTTPSURL("https://cdn.example.com/a.jpg") == "https://cdn.example.com/a.jpg")
        #expect(StudioPostStats.validHTTPSURL("http://cdn.example.com/a.jpg") == nil)
        #expect(StudioPostStats.validHTTPSURL("javascript:alert(1)") == nil)
        #expect(StudioPostStats.validHTTPSURL("") == nil)

        let legacy = #"{"platform":"youtube","postID":"v0","title":"Old","postedAt":0,"url":"https://youtu.be/v0","metrics":{}}"#
        let decoded = try JSONDecoder().decode(StudioPostStats.self, from: Data(legacy.utf8))
        #expect(decoded.thumbnailURL == nil)

        let ytStub = routed([
            "/token": ["access_token": "a1", "expires_in": 3600],
            "/channels": ["items": [["statistics": ["subscriberCount": "10"],
                                     "contentDetails": ["relatedPlaylists": ["uploads": "UU"]]]]],
            "/playlistItems": ["items": [[
                "snippet": ["title": "YT", "publishedAt": "2026-11-28T15:00:00Z",
                            "resourceId": ["videoId": "v1"],
                            "thumbnails": ["high": ["url": "https://img.example.com/hq.jpg"],
                                           "maxres": ["url": "http://insecure.example.com/max.jpg"]]]]]],
            "/videos": ["items": []],
            "/v2/reports": ["columnHeaders": [], "rows": []],
        ])
        let ytReport = try await reader(MemoryStudioVault(["google-oauth-client": "c|s", "youtube-refresh:UCtest": "r"]), ytStub).read(ytAccount)
        #expect(ytReport.posts.first?.thumbnailURL == "https://img.example.com/hq.jpg")

        let ttStub = routed([
            "/oauth/token/": ["access_token": "act", "refresh_token": "rft"],
            "/video/list/": ["data": ["videos": [["id": "t1", "title": "TT", "create_time": 1_795_900_000,
                                                  "share_url": "https://t/1", "cover_image_url": "https://cdn.example.com/tt.jpg"]]]],
            "/user/info/": ["data": ["user": ["follower_count": 5]]],
        ])
        let ttReport = try await reader(MemoryStudioVault(["tiktok-client": "k|s", "tiktok-token:open-1": "rft"]), ttStub).read(ttAccount)
        #expect(ttReport.posts.first?.thumbnailURL == "https://cdn.example.com/tt.jpg")

        let metaStub = routed([
            "/ig-1": ["followers_count": 1],
            "/ig-1/media": ["data": [["id": "m1", "caption": "IG", "timestamp": "2026-11-22T10:00:00+0000",
                                      "permalink": "https://ig/1", "thumbnail_url": "https://cdn.example.com/ig.jpg"]]],
            "/m1/insights": ["data": []],
            "/page-1": ["followers_count": 1],
            "/page-1/video_reels": ["data": [["id": "f1", "description": "FB", "created_time": "2026-11-16T12:00:00+0000",
                                              "permalink_url": "/reel/f1", "picture": "https://cdn.example.com/fb.jpg"]]],
            "/f1/video_insights": ["data": []],
        ])
        let igReport = try await reader(MemoryStudioVault(["meta-page:page-1": "EAA"]), metaStub).read(igAccount)
        let fbReport = try await reader(MemoryStudioVault(["meta-page:page-1": "EAA"]), metaStub).read(fbAccount)
        #expect(igReport.posts.first?.thumbnailURL == "https://cdn.example.com/ig.jpg")
        #expect(fbReport.posts.first?.thumbnailURL == "https://cdn.example.com/fb.jpg")

        let pinAccount = StudioAccount(platform: .pinterest, ref: "u/b", brand: "Test Brand", handle: "u")
        let pinStub = routed([
            "/oauth/token": ["access_token": "pa1", "expires_in": 3600],
            "/boards/b/pins": ["items": [["id": "p1", "title": "Pin", "created_at": "2026-11-20T12:00:00",
                                          "media": ["images": ["600x": ["url": "https://i.pinimg.example/600.jpg"]]]]]],
            "/pins/p1/analytics": ["all": [:]],
        ])
        let pinReport = try await reader(MemoryStudioVault(["pinterest-client": "p|s", "pinterest-token:u": "pt"]), pinStub).read(pinAccount)
        #expect(pinReport.posts.first?.thumbnailURL == "https://i.pinimg.example/600.jpg")
    }
}

@Suite struct StudioWriterTests {
    @Test func titleChangeKeepsTheRestOfTheSnippet() async throws {
        let stub = routed([
            "/token": ["access_token": "a1", "expires_in": 3600],
            "/videos": ["items": [["snippet": ["title": "honey is crazy", "description": "old desc", "tags": ["honey"],
                                               "categoryId": "27", "channelTitle": "x", "thumbnails": [:]]]]],
        ])
        let vault = MemoryStudioVault(["google-oauth-client": "c|s", "youtube-refresh:UCtest": "r"])
        let w = StudioWriter(tokens: StudioTokens(vault: vault, http: stub), http: stub)
        try await w.setYouTubeTitle(ytAccount, video: "v1", title: " Why Honey Never Spoils ")
        let put = try #require(stub.requests.first { $0.httpMethod == "PUT" })
        let body = try #require(JSONSerialization.jsonObject(with: put.httpBody!) as? [String: Any])
        let snippet = try #require(body["snippet"] as? [String: Any])
        #expect(body["id"] as? String == "v1")
        #expect(snippet["title"] as? String == "Why Honey Never Spoils")
        #expect(snippet["description"] as? String == "old desc")
        #expect(snippet["tags"] as? [String] == ["honey"])
        #expect(snippet["categoryId"] as? String == "27")
        #expect(snippet["thumbnails"] == nil)
        #expect(put.url!.absoluteString.contains("part=snippet"))
    }

    @Test func badTitlesAreRefusedBeforeAnyCall() async {
        let stub = StubTransport(script: [])
        let w = StudioWriter(tokens: StudioTokens(vault: MemoryStudioVault(), http: stub), http: stub)
        await #expect(throws: StudioError.badAnswer("YouTube titles can't contain < or >.")) {
            try await w.setYouTubeTitle(ytAccount, video: "v1", title: "a <b>")
        }
        #expect(StudioWriter.titleProblem(String(repeating: "x", count: 101)) != nil)
        #expect(stub.requests.isEmpty)
    }
}

@Suite struct StudioSEOTests {
    let kws = [StudioKeyword(phrase: "why honey never spoils", rank: 1), StudioKeyword(phrase: "does honey expire", rank: 2)]

    @Test func keywordsComeInSuggestionOrder() async throws {
        let stub = StubTransport { _ in
            HTTPReply(status: 200, data: try JSONSerialization.data(withJSONObject:
                ["honey", ["why honey never spoils", "honey facts", "why honey never spoils"]]))
        }
        let out = try await StudioSEO(http: stub).keywords("Honey", for: .youtube)
        #expect(out == [StudioKeyword(phrase: "why honey never spoils", rank: 1), StudioKeyword(phrase: "honey facts", rank: 2)])
        #expect(stub.requests[0].url!.absoluteString.contains("ds=yt"))
    }

    @Test func aWeakTitleScoresLowAndSaysWhy() {
        let s = StudioSEO.score("honey is crazy", for: .youtube, keywords: kws)
        #expect(s.value < 50)
        #expect(s.reasons.contains("Add a searched phrase, like \"why honey never spoils\""))
    }

    @Test func aGoodTitleScoresHigh() {
        let s = StudioSEO.score("Why Honey Never Spoils (3,000-Year-Old Honey Is Still Edible)", for: .youtube, keywords: kws)
        #expect(s.value >= 85, "\(s)")
    }

    @Test func captionsNeedHashtagsOnTikTok() {
        let s = StudioSEO.score("Why honey never spoils, even after 3,000 years in a tomb. Here is the science behind it",
                                for: .tiktok, keywords: kws)
        #expect(s.reasons.contains("Add 3 more hashtags"))
        let tagged = StudioSEO.score("Why honey never spoils\n#honey #science #history",
                                     for: .tiktok, keywords: kws)
        #expect(!tagged.reasons.contains { $0.contains("hashtag") }, "\(tagged)")
    }

    struct FixedEngine: HiveAIEngine {
        var name: String { "fixed" }
        func unavailableReason() async -> String? { nil }
        func answer(_ prompt: String, instructions: String) async throws -> String { "\"Why Honey Never Spoils\"\n" }
    }

    @Test func rewriteTrimsQuotes() async {
        let out = await StudioSEO.rewrite("honey is crazy", for: .youtube, keywords: kws, ai: HiveAI(engines: [FixedEngine()]))
        #expect(out == "Why Honey Never Spoils")
    }
}
