# HiveEntitlements: paid add-ons

Build 2 of the Hive build plan (2026-12-05, `System/Research/2026-12-05/hive-audit/PLAN.md`). Free core: HiveMind AI, HiveScore, HiveGrind, HiveWorld. Paid add-ons: HiveBeat, HiveStudio, HiveRounds, sold one by one and as bundles. Ported from DueCheck's `PaywallKit` (one "Pro" flag) to one entitlement per add-on.

## Pieces
| Piece | Where | What |
|---|---|---|
| `Entitlement` | hive-kit `HiveEntitlements` | `beat`, `studio`, `rounds`; bundle tiers `creator`, `pro` |
| `EntitlementConfig` | hive-kit | product ID → what it unlocks, terms and privacy links, Family Sharing on/off; JSON-loadable; `problems()` |
| `EntitlementLogic` | hive-kit | pure: live transactions → `Entitlements` (tested on Linux too) |
| `SubscriptionStore` | hive-kit (Apple only) | StoreKit 2: products, current entitlements, purchase, restore, `Transaction.updates`; Billing Grace Period keeps access; a timer re-reads at the next expiry (an expiry makes no transaction) |
| `\.entitlements`, `.hiveEntitlements(store)` | hive-kit (Apple only) | the SwiftUI environment: `entitlements.has(.studio)`; re-reads when the app comes to the front |
| `HiveLockedCard`, `HivePaywallSheet`, `HiveGate` | hive-design | the locked card and the paywall sheet (UI lives in hive-design) |

## Use in an app
```swift
import HiveEntitlements

@main struct App: SwiftUI.App {
    @State private var store = SubscriptionStore(config: try! .load(from: Bundle.main.url(forResource: "entitlements", withExtension: "json")!))
    var body: some Scene {
        WindowGroup { RootView().hiveEntitlements(store).task { store.start() } }
    }
}

// Any screen (hive-design):
HiveGate(.studio, pitch: "Per-post numbers and SEO for your channels") { StudioView() }
```
Debug screenshots: launch argument `-HiveEntitlementsForce studio,beat` (or `all`); Debug builds only.

## Proposed products (not created; App Store Connect is Noah's call)
`EntitlementConfig.proposedHive(prefix:privacyURL:)`; the local test file `Tests/HiveEntitlementsTests/Hive.storekit` mirrors it (a test keeps them equal). Prices in the test file are placeholders.

| Product ID | Unlocks | Group |
|---|---|---|
| `com.noahdabney.hive.beat.monthly` / `.yearly` | beat | Hive Beat |
| `com.noahdabney.hive.studio.monthly` / `.yearly` | studio | Hive Studio |
| `com.noahdabney.hive.rounds.monthly` / `.yearly` | rounds | Hive Rounds |
| `com.noahdabney.hive.creator.monthly` / `.yearly` | creator, studio, rounds | Hive Bundles (level 2) |
| `com.noahdabney.hive.pro.monthly` / `.yearly` | pro, beat, studio, rounds | Hive Bundles (level 1) |

One subscription group per add-on so add-ons stack; bundles share one group so Creator → Pro is an upgrade. A bundle and a single add-on it holds can both be active (two groups): the paywall shows both, and an app should not upsell a single add-on to a bundle owner (it already `has` it, so `HiveGate` shows the screen, not the card).

## Tests
- `EntitlementLogicTests` (Linux and Mac, `swift test`): grants, bundles, expiry, billing grace period, the next expiry time, refund, upgrade, unknown products, Family Sharing, config JSON, the `.storekit` file matches the catalogue.
- `StoreKitSessionTests` (StoreKit Testing): load products, purchase, a bundle bought outside the app, restore on a fresh store, expiry with the store's own timer (one period every two seconds), refund. `SKTestSession` refuses a test process that is not inside an app (`notEntitled` under `swift test` and under the package scheme on the simulator), so these run hosted in the never-shipped `StoreKitHost` app: `cd StoreKitHost && ~/agent-rules/scripts/heavy-guard --retry-quiet hive-kit-storekit -- xcodebuild -project StoreKitHost.xcodeproj -scheme StoreKitHost -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test`. Its scheme also points Run at `Hive.storekit`, so an app can copy that setup.
