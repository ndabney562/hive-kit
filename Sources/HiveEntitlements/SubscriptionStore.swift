#if canImport(StoreKit)
import Foundation
import Observation
import StoreKit

/// StoreKit 2 entitlement state for one app. Create once at launch, call `start()`, read `entitlements` or `has(_:)`.
/// Verification is Apple's on-device JWS check (`VerificationResult`); unverified transactions never unlock.
/// Ported from DueCheck's PaywallKit `SubscriptionStore` (one `isPro` flag) to one entitlement per add-on.
@MainActor
@Observable
public final class SubscriptionStore {
    public let config: EntitlementConfig
    /// Loaded products, in config order.
    public private(set) var products: [Product] = []
    public private(set) var entitlements: Entitlements
    public private(set) var lastError: String?

    /// Debug-only override (launch argument `-HiveEntitlementsForce "studio,beat"` or `all`).
    private let forced: Set<Entitlement>
    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    /// Wakes the store when the next live subscription runs out (see `EntitlementLogic.nextChange`).
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private let now: @Sendable () -> Date

    public init(config: EntitlementConfig, defaults: UserDefaults = .standard,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.config = config
        self.now = now
        #if DEBUG
        forced = EntitlementLogic.forced(defaults.string(forKey: "HiveEntitlementsForce"))
        #else
        forced = []
        #endif
        entitlements = Entitlements(forced)
    }

    isolated deinit {
        updatesTask?.cancel()
        expiryTask?.cancel()
    }

    public func has(_ entitlement: Entitlement) -> Bool {
        entitlements.has(entitlement)
    }

    /// Loads products, reads current entitlements and listens for renewals, expiries, refunds and Ask to Buy approvals.
    public func start() {
        guard updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            for await update in Transaction.updates {
                if case .verified(let t) = update { await t.finish() }
                await self?.refreshEntitlements()
            }
        }
        Task {
            await loadProducts()
            await refreshEntitlements()
        }
    }

    public func loadProducts() async {
        do {
            let loaded = try await Product.products(for: config.productIDs)
            products = config.productIDs.compactMap { id in loaded.first { $0.id == id } }
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// The loaded products that unlock `entitlement` (its own plans and the bundles that hold it), in config order.
    public func products(unlocking entitlement: Entitlement) -> [Product] {
        let ids = config.productIDs(unlocking: entitlement)
        return products.filter { ids.contains($0.id) }
    }

    public func refreshEntitlements() async {
        var snapshots: [EntitlementSnapshot] = []
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result else { continue }
            snapshots.append(await Self.snapshot(t))
        }
        let at = now()
        let live = EntitlementLogic.entitlements(snapshots, config: config, now: at)
        entitlements = Entitlements(live.active.union(forced))
        scheduleRefresh(at: EntitlementLogic.nextChange(snapshots, config: config, now: at), from: at)
    }

    private func scheduleRefresh(at date: Date?, from start: Date) {
        expiryTask?.cancel()
        guard let date else { expiryTask = nil; return }
        let wait = max(date.timeIntervalSince(start), 0) + 1
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            await self?.refreshEntitlements()
        }
    }

    public enum PurchaseOutcome: Equatable, Sendable {
        case purchased, pending, cancelled, unverified
    }

    /// Buys `product` (StoreKit shows its own confirmation), finishes a verified transaction and re-reads
    /// entitlements. `pending` is Ask to Buy or Strong Customer Authentication: the result arrives later through
    /// `Transaction.updates`.
    @discardableResult
    public func purchase(_ product: Product) async throws -> PurchaseOutcome {
        let outcome: PurchaseOutcome
        switch try await product.purchase() {
        case .success(.verified(let t)):
            await t.finish()
            outcome = .purchased
        case .success(.unverified):
            outcome = .unverified
        case .pending:
            outcome = .pending
        case .userCancelled:
            outcome = .cancelled
        @unknown default:
            outcome = .cancelled
        }
        await refreshEntitlements()
        return outcome
    }

    /// Restore Purchases: syncs with the App Store (may ask the user to sign in), then re-reads entitlements.
    public func restore() async {
        do {
            try await AppStore.sync()
        } catch {
            lastError = error.localizedDescription
        }
        await refreshEntitlements()
    }

    static func snapshot(_ t: Transaction) async -> EntitlementSnapshot {
        // Billing Grace Period: StoreKit keeps a subscription in `currentEntitlements` past its expiry while a failed
        // renewal is retried; the renewal info says until when.
        var grace: Date?
        if t.productType == .autoRenewable, let status = await t.subscriptionStatus, status.state == .inGracePeriod,
           case .verified(let info) = status.renewalInfo {
            grace = info.gracePeriodExpirationDate
        }
        return EntitlementSnapshot(productID: t.productID, expirationDate: t.expirationDate,
                                   revocationDate: t.revocationDate, isUpgraded: t.isUpgraded,
                                   isFamilyShared: t.ownershipType == .familyShared,
                                   gracePeriodExpirationDate: grace)
    }
}
#endif
