import Foundation
import StoreKit
import StoreKitTest
import Testing
import HiveEntitlements

/// Purchase, restore, expiry and refund against the package's `Hive.storekit` file (StoreKit Testing, no App Store
/// account). Runs hosted in `StoreKitHost.app` on the simulator (see docs/entitlements.md). Serialized: one session at a time.
@MainActor
@Suite(.serialized)
struct StoreKitSessionTests {
    /// One session for the whole suite: a second `SKTestSession` resets the shared test store when the first one goes
    /// away, which broke whichever test was running then (seen 2026-12-05: purchase and expiry failed only after
    /// another test). Each test starts from no transactions.
    static let session: SKTestSession = {
        // The simulator reads the Mac's files, so the test uses the package's one copy of the file.
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Tests/HiveEntitlementsTests/Hive.storekit").standardized
        let session = try! SKTestSession(contentsOf: url)
        session.disableDialogs = true
        return session
    }()
    var session: SKTestSession { Self.session }
    let store: SubscriptionStore

    init() {
        Self.session.clearTransactions()
        store = SubscriptionStore(config: .proposedHive(privacyURL: URL(string: "https://example.com/privacy")!),
                                  defaults: UserDefaults(suiteName: "HiveEntitlementsTests-\(UUID())")!)
    }

    @Test func loadsEveryConfiguredProductInConfigOrder() async {
        await store.loadProducts()
        #expect(store.products.map(\.id) == store.config.productIDs)
        #expect(store.products(unlocking: .studio).map(\.id) == store.config.productIDs(unlocking: .studio))
    }

    /// A purchase reaches a running store through `Transaction.updates`, the path every real purchase takes
    /// (the paywall's own buy button, Ask to Buy approvals, a buy on another device). `Product.purchase()` itself waits
    /// for StoreKit's confirmation sheet, which a unit test cannot press, so the session makes the purchase.
    @Test func purchaseUnlocksTheAddOn() async throws {
        store.start()
        // Wait for the store to finish starting: on a cold simulator the first product load takes seconds, and a
        // purchase made before the listener runs reaches the store only at its next refresh (seen 2026-12-05).
        #expect(await eventually { !store.products.isEmpty })
        #expect(!store.has(.studio))
        try await session.buyProduct(identifier: "com.noahdabney.hive.studio.monthly")
        #expect(await eventually { store.has(.studio) })
        #expect(!store.has(.beat))
    }

    @Test func aBundleBoughtOutsideTheAppUnlocksItsAddOns() async throws {
        try await session.buyProduct(identifier: "com.noahdabney.hive.creator.yearly")
        await store.refreshEntitlements()
        #expect(store.entitlements.active == [.creator, .studio, .rounds])
    }

    @Test func restoreBringsBackAnEarlierPurchase() async throws {
        try await session.buyProduct(identifier: "com.noahdabney.hive.beat.monthly")
        // A fresh store (new install, new device) starts locked until it reads the account's transactions.
        let fresh = SubscriptionStore(config: store.config, defaults: UserDefaults(suiteName: "HiveEntitlementsTests-\(UUID())")!)
        #expect(!fresh.has(.beat))
        await fresh.restore()
        #expect(fresh.has(.beat))
    }

    /// The period runs out while the store stays open: no transaction arrives for an expiry, so the store's own
    /// timer at the expiry date has to lock the add-on (nothing in the test refreshes it).
    @Test func expiryLocksTheAddOnAgain() async throws {
        session.timeRate = .oneRenewalEveryTwoSeconds
        defer { session.timeRate = .realTime }
        store.start()
        #expect(await eventually { !store.products.isEmpty })
        try await session.buyProduct(identifier: "com.noahdabney.hive.rounds.monthly")
        // The user cancels (auto-renew off), so the period that is running is the last one.
        let id = try #require(session.allTransactions().first { $0.productIdentifier == "com.noahdabney.hive.rounds.monthly" }?.identifier)
        try session.disableAutoRenewForTransaction(identifier: id)
        #expect(await eventually { store.has(.rounds) })
        #expect(await eventually { !store.has(.rounds) })
    }

    @Test func refundLocksTheAddOnAgain() async throws {
        try await session.buyProduct(identifier: "com.noahdabney.hive.pro.monthly")
        await store.refreshEntitlements()
        #expect(store.has(.pro) && store.has(.beat))
        let id = try #require(session.allTransactions().first { $0.productIdentifier == "com.noahdabney.hive.pro.monthly" }?.identifier)
        try session.refundTransaction(identifier: id)
        #expect(await eventually { await store.refreshEntitlements(); return store.entitlements == .none })
    }

    /// StoreKit applies session changes asynchronously: check `condition` every 0.1 s for up to 10 s.
    private func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<200 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }
}
