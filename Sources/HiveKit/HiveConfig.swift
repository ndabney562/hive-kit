import Foundation

/// Where a Hive app finds its Mac-sync data on GitHub: the owner (user or organisation) and the repos and branches
/// the Mac publishes to (Hive build 1, 2026-12-05: no owner is ever hard-coded in shipped code).
///
/// `owner` nil means "not set": readers then use the signed-in GitHub login (`HiveConfigStore.resolve`), so an
/// install whose sign-in owns the repos keeps working with no setup, and anyone else simply gets no Mac-sync data.
public struct HiveConfig: Codable, Equatable, Sendable {
    /// Where `owner` came from: typed in Settings, or taken from the GitHub sign-in (forgotten on sign-out).
    public enum OwnerSource: String, Codable, Sendable {
        case settings, login
    }

    public var owner: String?
    public var ownerSource: OwnerSource?
    /// The planner's repo and branch (tempo.json).
    public var planRepo: String
    public var planBranch: String
    /// The Hive feed's repo and branch (`<app>.json` files).
    public var feedRepo: String
    public var feedBranch: String

    public init(owner: String? = nil, ownerSource: OwnerSource? = nil, planRepo: String = "hive-tempo",
                planBranch: String = "tempo", feedRepo: String = "hivemind", feedBranch: String = "hive") {
        self.owner = owner.flatMap(Self.cleanOwner)
        self.ownerSource = self.owner == nil ? nil : (ownerSource ?? .settings)
        self.planRepo = planRepo
        self.planBranch = planBranch
        self.feedRepo = feedRepo
        self.feedBranch = feedBranch
    }

    /// "owner/hive-tempo", or nil with no owner.
    public var planRepoPath: String? { owner.map { "\($0)/\(planRepo)" } }
    /// "owner/hivemind", or nil with no owner.
    public var feedRepoPath: String? { owner.map { "\($0)/\(feedRepo)" } }

    /// A GitHub login or organisation name: letters, digits and single hyphens, 1-39 characters. Anything else
    /// (a URL, "owner/repo", spaces) is nil, so a typo can't build a path into another repo.
    public static func cleanOwner(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...39).contains(s.count), !s.hasPrefix("-"), !s.hasSuffix("-"), !s.contains("--"),
              s.unicodeScalars.allSatisfy({ ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "-" })
        else { return nil }
        return s
    }

    /// "owner/repo" split in two; nil unless both halves are valid.
    public static func split(_ path: String) -> (owner: String, repo: String)? {
        let parts = path.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let owner = cleanOwner(String(parts[0])), let repo = cleanRepo(String(parts[1])) else {
            return nil
        }
        return (owner, repo)
    }

    /// A repo or branch name: letters, digits, `-`, `_`, `.`, no leading dot, 1-100 characters.
    public static func cleanRepo(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...100).contains(s.count), !s.hasPrefix("."),
              s.unicodeScalars.allSatisfy({ ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || "-_.".unicodeScalars.contains($0) })
        else { return nil }
        return s
    }

    /// This config with the signed-in login as owner, unless an owner is already set.
    public func adopting(login: String) -> HiveConfig {
        guard owner == nil, let clean = Self.cleanOwner(login) else { return self }
        var out = self
        out.owner = clean
        out.ownerSource = .login
        return out
    }

    /// This config without an owner taken from a sign-in (call on sign-out); a typed owner stays.
    public func forgettingLogin() -> HiveConfig {
        guard ownerSource == .login else { return self }
        var out = self
        out.owner = nil
        out.ownerSource = nil
        return out
    }
}

/// The app's saved `HiveConfig` (one `UserDefaults` key; pass an App Group suite to share it with a widget).
public struct HiveConfigStore: @unchecked Sendable {
    public static let key = "hive-config"
    /// Bumped by `forgetLogin()`: a `/user` reply that started before a sign-out is stale and never saved.
    static let generationKey = "hive-config-generation"
    let store: JSONDefaultsStore<HiveConfig>
    let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        store = JSONDefaultsStore(key: Self.key, defaults: defaults)
    }

    var generation: Int { defaults.integer(forKey: Self.generationKey) }

    public static var standard: HiveConfigStore { HiveConfigStore() }

    public func load() -> HiveConfig { store.load() ?? HiveConfig() }
    public func save(_ config: HiveConfig) { try? store.save(config) }

    /// The saved config, with the owner filled from the signed-in GitHub login the first time one is needed (the
    /// one-time migration for installs from before Hive build 1). Signed out, offline or no login: unchanged.
    public func resolve(with client: GitHubClient) async -> HiveConfig {
        let config = load()
        let started = generation
        guard config.owner == nil, let login = try? await client.login() else { return load() }
        // A sign-out during the request makes the reply stale; another call may have saved an owner meanwhile.
        let now = load()
        guard generation == started, now.owner == nil else { return now }
        let adopted = now.adopting(login: login)
        save(adopted)
        return adopted
    }

    /// Drops an owner that came from the sign-in (call on sign-out, so the next sign-in starts clean). A login
    /// lookup still in flight is discarded (Codex review, hive-kit PR 74).
    public func forgetLogin() {
        defaults.set(generation &+ 1, forKey: Self.generationKey)
        save(load().forgettingLogin())
    }
}

extension GitHubClient {
    /// The signed-in user's login (`GET /user`), or nil when the reply has none.
    public func login() async throws -> String? {
        guard let data = try await rest("/user"),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["login"] as? String
    }
}
