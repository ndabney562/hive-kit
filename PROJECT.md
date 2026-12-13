# Project: hive-kit

The Hive apps' shared logic as a Swift package (Noah, 2026-11-07: one Hive framework, "one shared package"; public like hive-design so Xcode and Linux CI fetch it with no sign-in). Replaces the old "copy, don't import" rule in each app.

- **Repo URL:** https://github.com/ndabney562/hive-kit (public)
- **Branch:** main (feature branches and PRs)
- **Test command:** `swift test && sh scripts/owner-literals.sh && sh scripts/owner-literals.test.sh && sh scripts/check-kit-pins.test.sh && sh scripts/hivepass-name.test.sh && sh scripts/testflight.test.sh && sh scripts/asc_check.test.sh && sh scripts/asc_public_link.test.sh && python3 -I scripts/test_evidence.py && (cd StoreKitHost && ~/agent-rules/scripts/heavy-guard --retry-quiet --skip-if-only "*.md,docs/*,.github/*,release-evidence/*" hive-kit-storekit -- xcodebuild -project StoreKitHost.xcodeproj -scheme StoreKitHost -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test)` (from the repo root; the last part runs the StoreKit tests hosted in a never-shipped app, which `SKTestSession` needs)
- **Stack:** Swift 6 package, Foundation only (Keychain code only where `Security` exists; `HivePass` uses StoreKit and SwiftUI only where they exist), macOS and Linux CI.

## Rules
- No secrets, tokens or personal data: the repo is public. The GitHub App client ID is public by design.
- Read-only GitHub: GET and GraphQL queries only.
- UI belongs in hive-design, not here.
- No owner literals (Hive build 1, 2026-12-05): the GitHub owner, repos and branches come from `HiveConfig` (settings, or the signed-in login), never a hard-coded name; `scripts/owner-literals.sh` fails on `ndabney562`, `/Users/` or `~/AI.Stuff` in `Sources`.

## Milestones
- [x] Package with HTTP, GitHub client and sign-in (from HiveTempo's newer copy), shared TestFlight script; tests pass
- [x] Public repo with CI and tag 1.0.0
- [x] Release evidence pack: `scripts/evidence.py` gates `testflight.sh` on tests + UI screenshots + build number, `releases` feed file (1.10.0, 2026-11-13)
- [x] HiveRounds uses it (hive-rounds PR 5)
- [x] HiveTempo uses it (its own copies removed)
- [x] HiveScore uses it (its own copies removed; gains HiveTempo's sign-out race fix)
- [x] HiveMind's iOS app uses it where it overlaps
- [x] Hive feed: three apps publish, one link live (spec 2026-11-08)
- [x] Paid add-ons: `HivePass` (StoreKit 2 store, entitlements in the SwiftUI environment, StoreKit tests; 1.36.0)
- [x] "How to use" guide data and checks (`Guide`, `GuideLaunch`, `GuideCoverage`; 1.8.0, hive-design plan 2026-11-11-hive-guide)
