import Foundation
import Testing
@testable import HiveEntitlements

struct EntitlementLogicTests {
    let privacy = URL(string: "https://example.com/privacy")!
    var config: EntitlementConfig { .proposedHive(privacyURL: privacy) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aSingleAddOnUnlocksOnlyItself() {
        let s = [EntitlementSnapshot(productID: "com.noahdabney.hive.studio.monthly", expirationDate: now + 60)]
        let e = EntitlementLogic.entitlements(s, config: config, now: now)
        #expect(e.has(.studio))
        #expect(!e.has(.beat) && !e.has(.rounds) && !e.has(.pro))
    }

    @Test func bundlesUnlockTheirTierAndEveryAddOnInside() {
        let pro = [EntitlementSnapshot(productID: "com.noahdabney.hive.pro.yearly", expirationDate: now + 60)]
        #expect(EntitlementLogic.entitlements(pro, config: config, now: now).active == Set(Entitlement.allCases).subtracting([.creator]))
        let creator = [EntitlementSnapshot(productID: "com.noahdabney.hive.creator.monthly", expirationDate: now + 60)]
        #expect(EntitlementLogic.entitlements(creator, config: config, now: now).active == [.creator, .studio, .rounds])
    }

    @Test func expiredRevokedUpgradedAndUnknownProductsUnlockNothing() {
        let id = "com.noahdabney.hive.beat.monthly"
        let dead = [
            EntitlementSnapshot(productID: id, expirationDate: now),
            EntitlementSnapshot(productID: id, expirationDate: now + 60, revocationDate: now - 1),
            EntitlementSnapshot(productID: id, expirationDate: now + 60, isUpgraded: true),
            EntitlementSnapshot(productID: "com.noahdabney.vehicledue.pro.monthly", expirationDate: now + 60),
        ]
        #expect(EntitlementLogic.entitlements(dead, config: config, now: now) == .none)
        // No expiry date = a lifetime unlock.
        #expect(EntitlementLogic.entitlements([EntitlementSnapshot(productID: id, expirationDate: nil)],
                                              config: config, now: now).has(.beat))
    }

    @Test func aBillingGracePeriodKeepsAccessPastTheExpiry() {
        let lapsed = EntitlementSnapshot(productID: "com.noahdabney.hive.studio.monthly",
                                         expirationDate: now.addingTimeInterval(-3600),
                                         gracePeriodExpirationDate: now.addingTimeInterval(3 * 86400))
        #expect(EntitlementLogic.entitlements([lapsed], config: config, now: now).has(.studio))
        #expect(!EntitlementLogic.entitlements([lapsed], config: config, now: now.addingTimeInterval(4 * 86400)).has(.studio))
    }

    @Test func nextChangeIsTheSoonestLiveAccessEnd() {
        let soon = now.addingTimeInterval(60), later = now.addingTimeInterval(3600)
        let snapshots = [
            EntitlementSnapshot(productID: "com.noahdabney.hive.studio.monthly", expirationDate: later),
            EntitlementSnapshot(productID: "com.noahdabney.hive.beat.monthly", expirationDate: soon),
            EntitlementSnapshot(productID: "com.noahdabney.hive.rounds.monthly", expirationDate: now.addingTimeInterval(-1)),
            EntitlementSnapshot(productID: "com.other.app.thing", expirationDate: now.addingTimeInterval(5)),
        ]
        #expect(EntitlementLogic.nextChange(snapshots, config: config, now: now) == soon)
        #expect(EntitlementLogic.nextChange([EntitlementSnapshot(productID: "com.noahdabney.hive.pro.yearly",
                                                                 expirationDate: nil)],
                                            config: config, now: now) == nil)
    }

    @Test func familySharingFollowsTheConfig() {
        let shared = [EntitlementSnapshot(productID: "com.noahdabney.hive.rounds.monthly", expirationDate: now + 60,
                                          isFamilyShared: true)]
        #expect(EntitlementLogic.entitlements(shared, config: config, now: now).has(.rounds))
        let noSharing = EntitlementConfig(products: config.products, privacyURL: privacy, allowsFamilySharing: false)
        #expect(EntitlementLogic.entitlements(shared, config: noSharing, now: now) == .none)
    }

    @Test func productIDsComeFromTheConfig() {
        let mine = EntitlementConfig(products: [ProductGrant(id: "app.x.studio", grants: [.studio])], privacyURL: privacy)
        #expect(mine.productIDs == ["app.x.studio"])
        #expect(EntitlementConfig.proposedHive(prefix: "app.y", privacyURL: privacy).productIDs.allSatisfy { $0.hasPrefix("app.y.") })
        #expect(config.productIDs(unlocking: .beat) == ["com.noahdabney.hive.beat.monthly", "com.noahdabney.hive.beat.yearly",
                                                        "com.noahdabney.hive.pro.monthly", "com.noahdabney.hive.pro.yearly"])
        #expect(!config.productIDs.contains { $0.contains("vehicledue") })
    }

    @Test func configRoundTripsThroughJSONAndFlagsMistakes() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "hive-entitlements-\(UUID()).json")
        try JSONEncoder().encode(config).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try EntitlementConfig.load(from: url) == config)
        #expect(config.problems().isEmpty)
        let bad = EntitlementConfig(products: [ProductGrant(id: "a", grants: []), ProductGrant(id: "a", grants: [.pro])],
                                    privacyURL: privacy)
        #expect(bad.problems() == ["a unlocks nothing", "a is listed twice", "a grants pro but no add-on"])
        #expect(EntitlementConfig(products: [], privacyURL: privacy).problems() == ["no products"])
    }

    @Test func forcedOverrideParsesNames() {
        #expect(EntitlementLogic.forced(nil).isEmpty)
        #expect(EntitlementLogic.forced("studio, beat,nope") == [.studio, .beat])
        #expect(EntitlementLogic.forced("all") == Set(Entitlement.allCases))
    }

    /// The local StoreKit test file must sell exactly the proposed catalogue, so a local run tests what ships.
    @Test func storeKitFileMatchesTheProposedCatalogue() throws {
        let url = try #require(Bundle.module.url(forResource: "Hive", withExtension: "storekit"))
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let groups = try #require(json["subscriptionGroups"] as? [[String: Any]])
        let ids = groups.flatMap { ($0["subscriptions"] as? [[String: Any]] ?? []).compactMap { $0["productID"] as? String } }
        #expect(Set(ids) == Set(config.productIDs))
        #expect(ids.count == config.productIDs.count)
    }
}
