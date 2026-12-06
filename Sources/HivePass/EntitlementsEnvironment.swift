#if canImport(SwiftUI) && canImport(StoreKit)
import SwiftUI

public extension EnvironmentValues {
    /// What the user holds. Read it in any view: `@Environment(\.entitlements) var entitlements`, then
    /// `entitlements.has(.studio)`. Default: nothing unlocked.
    @Entry var entitlements: Entitlements = .none
}

public extension View {
    /// Puts the store's entitlements and the store itself (for the paywall sheet) into the environment, and re-reads
    /// entitlements each time the app comes to the front. Apply once at the app root: `.hivePass(store)`.
    func hivePass(_ store: SubscriptionStore) -> some View {
        modifier(HivePassModifier(store: store))
    }
}

private struct HivePassModifier: ViewModifier {
    let store: SubscriptionStore
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .environment(\.entitlements, store.entitlements)
            .environment(store)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await store.refreshEntitlements() } }
            }
    }
}
#endif
