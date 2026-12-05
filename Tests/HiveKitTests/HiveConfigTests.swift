import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import HiveKit

/// Hive build 1 (2026-12-05): owner, repos and branches come from settings or the sign-in, never a literal.
struct HiveConfigTests {
    func freshStore() -> HiveConfigStore {
        let suite = "hive-config-test-\(UUID().uuidString)"
        return HiveConfigStore(defaults: UserDefaults(suiteName: suite)!)
    }

    @Test func emptyConfigHasNoRepoPaths() {
        let c = HiveConfig()
        #expect(c.owner == nil)
        #expect(c.planRepoPath == nil)
        #expect(c.feedRepoPath == nil)
        #expect(c.planBranch == "tempo")
        #expect(c.feedBranch == "hive")
    }

    @Test func typedOwnerBuildsBothPaths() {
        let c = HiveConfig(owner: " friend-1 ")
        #expect(c.owner == "friend-1")
        #expect(c.ownerSource == .settings)
        #expect(c.planRepoPath == "friend-1/hive-tempo")
        #expect(c.feedRepoPath == "friend-1/hivemind")
    }

    @Test func badOwnersAreRefused() {
        for bad in ["", "a/b", "-x", "x-", "a--b", "has space", "https://github.com/x", String(repeating: "a", count: 40), "ü"] {
            #expect(HiveConfig.cleanOwner(bad) == nil, "\(bad)")
            #expect(HiveConfig(owner: bad).owner == nil)
        }
        #expect(HiveConfig.split("me/hive-tempo")! == ("me", "hive-tempo"))
        #expect(HiveConfig.split("me/../x") == nil)
        #expect(HiveConfig.split("me") == nil)
        #expect(HiveConfig.split("me/.git") == nil)
    }

    @Test func loginFillsOnlyAnEmptyOwnerAndIsForgottenOnSignOut() {
        let adopted = HiveConfig().adopting(login: "someone")
        #expect(adopted.owner == "someone")
        #expect(adopted.ownerSource == .login)
        #expect(adopted.forgettingLogin() == HiveConfig())
        let typed = HiveConfig(owner: "team").adopting(login: "someone")
        #expect(typed.owner == "team")
        #expect(typed.forgettingLogin().owner == "team")
    }

    @Test func storeRoundTripsAndStartsEmpty() {
        let store = freshStore()
        #expect(store.load() == HiveConfig())
        store.save(HiveConfig(owner: "me", planBranch: "plan"))
        #expect(store.load().planRepoPath == "me/hive-tempo")
        #expect(store.load().planBranch == "plan")
    }

    @Test func resolveMigratesTheSignedInLoginOnce() async throws {
        let feed = HiveFeedTests()
        let stub = StubTransport { req in
            req.url!.path == "/user" ? json(["login": "owner-a"]) : json(["message": "Not Found"], status: 404)
        }
        let store = freshStore()
        let client = feed.client(stub)
        #expect(await store.resolve(with: client).owner == "owner-a")
        #expect(store.load().ownerSource == .login)
        _ = await store.resolve(with: client)
        #expect(stub.requests.filter { $0.url!.path == "/user" }.count == 1)
        store.forgetLogin()
        #expect(store.load().owner == nil)
    }

    @Test func resolveKeepsATypedOwner() async {
        let feed = HiveFeedTests()
        let stub = StubTransport { _ in json(["login": "someone-else"]) }
        let store = freshStore()
        store.save(HiveConfig(owner: "typed"))
        #expect(await store.resolve(with: feed.client(stub)).owner == "typed")
        #expect(stub.requests.isEmpty)
    }

    @Test func feedReaderUsesTheConfiguredRepoAndBranch() async throws {
        let feed = HiveFeedTests()
        let data = try feed.fixture("hive-tempo")
        let stub = StubTransport { _ in feed.contents(data) }
        let store = freshStore()
        store.save(HiveConfig(owner: "team", feedRepo: "feeds", feedBranch: "live"))
        let read = try await HiveFeedReader(client: feed.client(stub), store: store).read("hive-tempo", as: TempoSummary.self)
        #expect(read?.summary.done == 3)
        #expect(stub.requests[0].url?.absoluteString
                == "https://api.github.com/repos/team/feeds/contents/hive-tempo.json?ref=live")
    }

    @Test func feedReaderWithNoOwnerAndNoLoginReadsNothing() async throws {
        let feed = HiveFeedTests()
        let stub = StubTransport { _ in json(["message": "Not Found"], status: 404) }
        let read = try await HiveFeedReader(client: feed.client(stub), store: freshStore()).read("hive-tempo", as: TempoSummary.self)
        #expect(read == nil)
        #expect(!stub.requests.contains { $0.url!.path.contains("/contents/") })
    }

    @Test func aSignOutDuringTheLookupIsNotUndone() async {
        let feed = HiveFeedTests()
        let store = freshStore()
        let stub = StubTransport { _ in
            store.forgetLogin()  // the user signs out while /user is in flight
            return json(["login": "old-account"])
        }
        #expect(await store.resolve(with: feed.client(stub)).owner == nil)
        #expect(store.load().owner == nil)
    }
}
