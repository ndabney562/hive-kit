import Foundation

/// What a paid product unlocks. The free core (HiveMind AI, HiveScore, HiveGrind, HiveWorld) needs none.
/// Add-ons: `beat`, `studio`, `rounds`. Bundle tiers: `creator`, `pro`; a bundle product grants its own tier plus every
/// add-on it holds (set per product in `EntitlementConfig`), so `has(.studio)` is true for a Studio or a Pro buyer.
/// Ported from DueCheck's PaywallKit (2026-12-05), generalised from one "Pro" flag to one entitlement per add-on.
public enum Entitlement: String, CaseIterable, Codable, Sendable, Hashable {
    case beat, studio, rounds
    case creator, pro

    /// True for the bundle tiers.
    public var isBundle: Bool { self == .creator || self == .pro }

    /// The name people see on a locked card or the paywall.
    public var name: String {
        switch self {
        case .beat: "HiveBeat"
        case .studio: "HiveStudio"
        case .rounds: "HiveRounds"
        case .creator: "Hive Creator"
        case .pro: "Hive Pro"
        }
    }
}

/// The set a user holds right now. A value type, so SwiftUI views read it from the environment and tests compare it.
public struct Entitlements: Equatable, Sendable {
    public let active: Set<Entitlement>

    public init(_ active: Set<Entitlement> = []) {
        self.active = active
    }

    public static let none = Entitlements()

    public func has(_ entitlement: Entitlement) -> Bool {
        active.contains(entitlement)
    }

    /// True when the user holds at least one of `entitlements` (a screen that any of several add-ons unlocks).
    public func hasAny(_ entitlements: Set<Entitlement>) -> Bool {
        !active.isDisjoint(with: entitlements)
    }
}

/// One App Store product and what buying it unlocks.
public struct ProductGrant: Codable, Equatable, Sendable {
    public let id: String
    public let grants: Set<Entitlement>

    public init(id: String, grants: Set<Entitlement>) {
        self.id = id
        self.grants = grants
    }
}

/// What the store needs from an app: its products (shown in this order) and the two links App Review requires on
/// every subscription paywall (Guideline 3.1.2). Product IDs come from here, never from code in the store, so each app
/// (or a JSON file it ships) picks its own.
public struct EntitlementConfig: Codable, Equatable, Sendable {
    public let products: [ProductGrant]
    public let termsURL: URL
    public let privacyURL: URL
    /// When false, a Family Sharing transaction unlocks nothing (the product must also be family-shareable in App
    /// Store Connect for sharing to happen at all).
    public let allowsFamilySharing: Bool

    public init(products: [ProductGrant], termsURL: URL = EntitlementConfig.appleStandardEULA, privacyURL: URL,
                allowsFamilySharing: Bool = true) {
        self.products = products
        self.termsURL = termsURL
        self.privacyURL = privacyURL
        self.allowsFamilySharing = allowsFamilySharing
    }

    public var productIDs: [String] { products.map(\.id) }

    /// What `productID` unlocks; empty for a product this config does not know.
    public func grants(for productID: String) -> Set<Entitlement> {
        products.first { $0.id == productID }?.grants ?? []
    }

    /// The products that unlock `entitlement`, in config order (singles and the bundles that hold it).
    public func productIDs(unlocking entitlement: Entitlement) -> [String] {
        products.filter { $0.grants.contains(entitlement) }.map(\.id)
    }

    /// Reads a config an app ships as JSON (`products`, `termsURL`, `privacyURL`, `allowsFamilySharing`).
    public static func load(from url: URL) throws -> EntitlementConfig {
        try JSONDecoder().decode(EntitlementConfig.self, from: Data(contentsOf: url))
    }

    /// Mistakes that would sell something that unlocks nothing, or the wrong thing. Empty means fine.
    public func problems() -> [String] {
        var out: [String] = []
        if products.isEmpty { out.append("no products") }
        var seen = Set<String>()
        for p in products {
            if p.id.trimmingCharacters(in: .whitespaces).isEmpty { out.append("a product has an empty id") }
            if !seen.insert(p.id).inserted { out.append("\(p.id) is listed twice") }
            if p.grants.isEmpty { out.append("\(p.id) unlocks nothing") }
            for tier in p.grants where tier.isBundle && !p.grants.contains(where: { !$0.isBundle }) {
                out.append("\(p.id) grants \(tier.rawValue) but no add-on")
            }
        }
        return out
    }

    /// Apple's standard licence agreement, for apps that do not ship their own terms.
    public static let appleStandardEULA = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!

    /// The proposed Hive catalogue: monthly and yearly for each add-on and each bundle. Proposed only: no App Store
    /// Connect products exist yet (that is Noah's call), and the local `Hive.storekit` test file mirrors this list
    /// (a test keeps them equal). Creator = Studio + Rounds; Pro = every add-on.
    public static func proposedHive(prefix: String = "com.noahdabney.hive", privacyURL: URL) -> EntitlementConfig {
        let plans: [(String, Set<Entitlement>)] = [
            ("beat", [.beat]),
            ("studio", [.studio]),
            ("rounds", [.rounds]),
            ("creator", [.creator, .studio, .rounds]),
            ("pro", [.pro, .beat, .studio, .rounds]),
        ]
        let products = plans.flatMap { name, grants in
            ["monthly", "yearly"].map { ProductGrant(id: "\(prefix).\(name).\($0)", grants: grants) }
        }
        return EntitlementConfig(products: products, privacyURL: privacyURL)
    }
}

/// The parts of a StoreKit `Transaction` that decide access, so the decision is a pure function tested on Linux too.
public struct EntitlementSnapshot: Equatable, Sendable {
    public let productID: String
    public let expirationDate: Date?
    public let revocationDate: Date?
    public let isUpgraded: Bool
    public let isFamilyShared: Bool
    /// Set while a renewal payment has failed and Billing Grace Period keeps access on: the subscriber keeps the
    /// add-on until this date even though `expirationDate` has passed.
    public let gracePeriodExpirationDate: Date?

    public init(productID: String, expirationDate: Date?, revocationDate: Date? = nil, isUpgraded: Bool = false,
                isFamilyShared: Bool = false, gracePeriodExpirationDate: Date? = nil) {
        self.productID = productID
        self.expirationDate = expirationDate
        self.revocationDate = revocationDate
        self.isUpgraded = isUpgraded
        self.isFamilyShared = isFamilyShared
        self.gracePeriodExpirationDate = gracePeriodExpirationDate
    }

    /// When access ends: the later of the expiry and the grace period; nil for a lifetime unlock.
    public var accessEndDate: Date? {
        guard let expirationDate else { return nil }
        guard let grace = gracePeriodExpirationDate else { return expirationDate }
        return max(expirationDate, grace)
    }
}

public enum EntitlementLogic {
    /// True when the snapshot is live: not refunded or revoked, not replaced by an upgrade, not expired (no expiry =
    /// lifetime unlock; a billing grace period extends the expiry), and not family-shared when the config turns
    /// sharing off.
    public static func isLive(_ s: EntitlementSnapshot, config: EntitlementConfig, now: Date) -> Bool {
        s.revocationDate == nil
            && !s.isUpgraded
            && (s.accessEndDate.map { $0 > now } ?? true)
            && (config.allowsFamilySharing || !s.isFamilyShared)
    }

    /// Everything the live snapshots unlock. Products the config does not list unlock nothing.
    public static func entitlements(_ snapshots: [EntitlementSnapshot], config: EntitlementConfig,
                                    now: Date) -> Entitlements {
        var active = Set<Entitlement>()
        for s in snapshots where isLive(s, config: config, now: now) {
            active.formUnion(config.grants(for: s.productID))
        }
        return Entitlements(active)
    }

    /// The next moment a live snapshot runs out, so a running store re-reads then: an expiry while the app stays
    /// open (offline too) makes no new transaction, so nothing else would lock the add-on. Nil when nothing runs out.
    public static func nextChange(_ snapshots: [EntitlementSnapshot], config: EntitlementConfig,
                                  now: Date) -> Date? {
        snapshots.filter { isLive($0, config: config, now: now) && !config.grants(for: $0.productID).isEmpty }
            .compactMap(\.accessEndDate).min()
    }

    /// Debug override for screenshots and UI tests: launch argument `-HiveEntitlementsForce "studio,beat"`
    /// (or `all`). Unknown names are ignored.
    public static func forced(_ value: String?) -> Set<Entitlement> {
        guard let value, !value.isEmpty else { return [] }
        if value == "all" { return Set(Entitlement.allCases) }
        return Set(value.split(separator: ",").compactMap {
            Entitlement(rawValue: $0.trimmingCharacters(in: .whitespaces))
        })
    }
}
