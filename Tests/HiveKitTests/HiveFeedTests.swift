import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import HiveKit

struct HiveFeedTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../docs/hive-feed").standardized

    func fixture(_ app: String) throws -> Data { try Data(contentsOf: Self.fixtures.appendingPathComponent("\(app).json")) }

    func client(_ stub: StubTransport) -> GitHubClient {
        let clock = TestClock()
        let flow = DeviceFlow(clientID: "Iv1.test", transport: StubTransport(script: []), now: clock.now, sleep: clock.sleep)
        let safe = MemorySafe(Token(accessToken: "ghu_a", expiresAt: clock.now().addingTimeInterval(3600),
                                    refreshToken: "ghr_a", refreshExpiresAt: clock.now().addingTimeInterval(86400)))
        return GitHubClient(keeper: TokenKeeper(flow: flow, safe: safe), transport: stub, now: clock.now)
    }

    /// The contents API wraps the file in base64.
    func contents(_ data: Data, status: Int = 200) -> HTTPReply {
        json(["encoding": "base64", "content": data.base64EncodedString(options: .lineLength76Characters)], status: status)
    }

    @Test func decodesJobs() throws {
        let jobs = try HiveFeed.decode(fixture("jobs"), as: JobsSummary.self)
        #expect(jobs?.summary.counts.failed == 2)
        #expect(jobs?.summary.issues.first?.jobs == ["pinterest-pins", "Pinterest"])
        #expect(jobs?.summary.jobs.first?.cause == "sign-in or permission refused")
        #expect(jobs?.summary.jobs.first(where: { $0.name == "daily-check" })?.output == "2026-11-17 all green")
    }

    @Test func decodesTools() throws {
        let tools = try #require(try HiveFeed.decode(fixture("tools"), as: ToolsSummary.self))
        #expect(tools.summary.week.first?.name == "vidIQ")
        #expect(tools.summary.top() == "vidIQ, Firecrawl, brainstorming")
        #expect(tools.summary.weeks.count == 5)
        #expect(tools.summary.weeks.first?.usesTotal == 485)
        #expect(tools.summary.topPlugins.first?.plugin == "superpowers")
        #expect(tools.summary.installed.total == 598)
        #expect(tools.summary.neverUsed == 558)
        #expect(ToolsSummary.name("mcp:playwright:playwright") == "playwright")
        #expect(ToolsSummary.name("images-queue") == "images-queue")
    }

    @Test func decodesEachFixture() throws {
        let mind = try HiveFeed.decode(fixture("hivemind"), as: HiveMindSummary.self)
        #expect(mind?.summary.quota.first?.leftPct == 90)
        #expect(mind?.summary.alerts.first?.kind == "on_battery")
        let tempo = try HiveFeed.decode(fixture("hive-tempo"), as: TempoSummary.self)
        #expect(tempo?.summary.state == "inProgress")
        #expect(tempo?.summary.current?.until == "14:30")
        #expect(tempo?.detail?.branch == "tempo")
        let score = try HiveFeed.decode(fixture("health-score"), as: ScoreSummary.self)
        #expect(score?.summary.topFixes[0].points == 40)
        #expect(score?.summary.capped == true)
        #expect(score?.app == "health-score")
        let business = try HiveFeed.decode(fixture("ai-business-db"), as: BusinessSummary.self)
        #expect(business?.summary.daysTotal == 90)
        #expect(business?.summary.routes.first?.earnedUsd == 12.5)
        #expect(business?.summary.routes.last?.earnedUsd == nil)
        #expect(business?.summary.nextCheckpoint?.title == "route review")
        let world = try HiveFeed.decode(fixture("hiveworld"), as: WorldSummary.self)
        #expect(world?.summary.schemaVersion == 1)
        #expect(world?.summary.projects.count == 3)
        #expect(world?.summary.projects.first { $0.id == "ndabney562/etsy" }?.paused == true)
        #expect(world?.summary.projects.first?.reason == nil)
    }

    @Test func unknownFieldsIgnored() throws {
        var doc = try JSONSerialization.jsonObject(with: fixture("health-score")) as! [String: Any]
        doc["future"] = ["x": 1]
        let feed = try HiveFeed.decode(JSONSerialization.data(withJSONObject: doc), as: ScoreSummary.self)
        #expect(feed?.summary.score == 60)
    }

    @Test func staleAfterWindow() throws {
        let feed = try #require(try HiveFeed.decode(fixture("hive-tempo"), as: TempoSummary.self))
        let written = ISO8601DateFormatter().date(from: "2026-11-08T19:00:00Z")!
        #expect(!feed.isStale(now: written.addingTimeInterval(89 * 60)))
        #expect(feed.isStale(now: written.addingTimeInterval(91 * 60)))
    }

    @Test func schema2IsSkipped() throws {
        var doc = try JSONSerialization.jsonObject(with: fixture("hivemind")) as! [String: Any]
        doc["schema"] = 2
        #expect(try HiveFeed.decode(JSONSerialization.data(withJSONObject: doc), as: HiveMindSummary.self) == nil)
    }

    @Test func missingFileIsNil() async throws {
        let stub = StubTransport { _ in json(["message": "Not Found"], status: 404) }
        #expect(try await HiveFeedReader(client: client(stub), repo: "example/hivemind").read("hive-tempo", as: TempoSummary.self) == nil)
    }

    @Test func readsContentsAPIWithRef() async throws {
        let data = try fixture("hive-tempo")
        let stub = StubTransport { [self] _ in contents(data) }
        let feed = try await HiveFeedReader(client: client(stub), repo: "example/hivemind").read("hive-tempo", as: TempoSummary.self)
        #expect(feed?.summary.done == 3)
        #expect(stub.requests[0].url?.absoluteString
                == "https://api.github.com/repos/example/hivemind/contents/hive-tempo.json?ref=hive")
        #expect(stub.requests[0].httpMethod == "GET")
    }

    @Test func decodesScoreReposReleasesAndIdeas() throws {
        let score = try HiveFeed.decode(Data(#"{"schema":1,"app":"health-score","written_at":"2026-11-15T10:00:00Z","stale_after_minutes":90,"summary":{"method":9,"score":92,"word":"healthy","capped":false,"top_fixes":[],"repos":[{"repo":"ndabney562/hive-tempo","score":95}]}}"#.utf8), as: ScoreSummary.self)
        #expect(score?.summary.repos == [.init(repo: "ndabney562/hive-tempo", score: 95)])

        let rel = try HiveFeed.decode(Data(#"{"schema":1,"app":"releases","written_at":"2026-11-15T11:43:00Z","stale_after_minutes":10080,"summary":{"app":"hive-score","version":"1.0","build":"20261115.1143","commit":"abc1234","at":"2026-11-15T11:43:00Z","ready":true,"tests_passed":119,"screens":11,"under_load":false}}"#.utf8), as: ReleasesSummary.self)
        #expect(rel?.summary.app == "hive-score")
        #expect(rel?.summary.testsPassed == 119)
        #expect(rel?.summary.ready == true)
        // A file from before 1.21.0 gives its one release.
        #expect(rel?.summary.releases.map(\.build) == ["20261115.1143"])
        #expect(rel?.summary.releases.first?.checks == nil)

        // 1.21.0 (Release 14): the newest release of each app, with what to check on the phone.
        let example = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../docs/hive-feed/releases.json"))
        let both = try #require(try HiveFeed.decode(example, as: ReleasesSummary.self))
        #expect(both.summary.releases.map(\.app) == ["ExampleApp", "OtherApp"])
        #expect(both.summary.releases.first?.checks == ["New sample card"])
        #expect(both.summary.releases.first?.baseline == "20991231.0900")
        #expect(both.summary.releases.last?.override == "Example override: simulator down")

        let ideas = try HiveFeed.decode(Data(#"{"schema":1,"app":"ideas","written_at":"2026-11-15T08:00:00Z","stale_after_minutes":11520,"summary":{"ideas":[{"asked_on":"2026-11-15","n":1,"kind":"feature","title":"Quick add","why_now":"Helps focus","size":"S","ais":["Claude"]}]}}"#.utf8), as: IdeasSummary.self)
        #expect(ideas?.summary.ideas.first?.askedOn == "2026-11-15")
        #expect(ideas?.summary.ideas.first?.ais == ["Claude"])
    }

    @Test func decodesBusinessLabAndOlderFeedsWithoutLab() throws {
        let withLab = try #require(try HiveFeed.decode(fixture("ai-business-db"), as: BusinessSummary.self))
        let lab = try #require(withLab.summary.lab)
        #expect(lab.running == 1)
        #expect(lab.completed == 0)
        #expect(lab.dueForCheck == 0)
        #expect(lab.pilotUnusedDays == 0)
        #expect(lab.pilotStopAfterDays == 14)
        #expect(lab.experiments.first?.id == "sample-title-test")
        #expect(lab.experiments.first?.observedDirection == "insufficient_data")
        #expect(lab.experiments.first?.causation == "none_measured")
        #expect(lab.experiments.first?.decision == nil)

        let older = try #require(try HiveFeed.decode(Data(#"{"schema":1,"app":"ai-business-db","written_at":"2026-11-09T17:00:00Z","stale_after_minutes":360,"summary":{"day":1,"days_total":90,"ends":"2027-02-06","earned_usd":0,"routes":[],"next_checkpoint":null}}"#.utf8), as: BusinessSummary.self))
        #expect(older.summary.lab == nil)
    }
}
