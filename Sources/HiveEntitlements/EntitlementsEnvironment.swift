#if canImport(SwiftUI) && canImport(StoreKit)
import SwiftUI

public extension EnvironmentValues {
    /// What the user holds. Read it in any view: `@Environment(\.entitlements) var entitlements`, then
    /// `entitlements.has(.studio)`. Default: nothing unlocked.
    @Entry var entitlements: Entitlements = .none
}

public extension View {
    /// Puts the store's entitlements and the store itself (for the paywall sheet) into the environment.
    /// Apply once at the app root: `.hiveEntitlements(store)`.
    func hiveEntitlements(_ store: SubscriptionStore) -> some View {
        environment(\.entitlements, store.entitlements).environment(store)
    }
}
#endif
