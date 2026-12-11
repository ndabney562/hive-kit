<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/ndabney562/ndabney562/main/assets/banners/hive-kit-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/ndabney562/ndabney562/main/assets/banners/hive-kit-light.svg">
  <img alt="HiveKit" src="https://raw.githubusercontent.com/ndabney562/ndabney562/main/assets/banners/hive-kit-dark.svg" width="100%">
</picture>

<br/>

<p><code>Swift 6.0 · Foundation · CloudKit · SwiftPM</code> · <a href="#connected-projects">Connected Projects</a> · <a href="https://github.com/ndabney562">← Noah Dabney</a></p>

</div>

<br/>

<br/>

The visual layer lives in [hive-design](https://github.com/ndabney562/hive-design); everything else a second Hive app needs lives here.

## Capabilities

- **HTTP:** `HTTPTransport`, `HTTPReply`, `URLSessionTransport` (ephemeral session), `URLRequest.form`.
- **GitHub (read-only):** `GitHubClient` (`rest`, `graphql`, one retry after a refresh, rate limits as `FetchError.rateLimited`), device-flow sign-in (`DeviceFlow`, `TokenKeeper`, `SharedTokenSafe.hive(service: <bundle id>)`: one sign-in shared by every Hive app through the Keychain group `$(AppIdentifierPrefix)com.noahdabney.hive` using entitlement `keychain-access-groups` plus Info.plist key `HiveKeychainGroup`; an app's older own token moves in on first read, and sign-out signs every app out since 1.5.0; widgets read it through `ReadOnlyTokenSafe`, which never refreshes, writes, or signs out since 1.11.0).
- **Hive feed:** `HiveFeedReader(client:)` reads `<app>.json` from the `hive` branch with the user's GitHub token; `HiveFeedReader(fetch:)` (since 1.6.1; tag 1.6.0 was pushed on the wrong commit by mistake and holds 1.5.0 code, so depend on 1.6.1) takes the files from any other source, such as HiveMind's iPhone asking its Mac hub. `statuses(except:)` gives each Hive app's status line.
- **HiveAI (since 1.7.0):** `HiveAI(engines:)` tries each `HiveAIEngine` in order (on-device model, the Mac hub) and falls back to a paste prompt (`HiveAIResult.pastePrompt`, `OpenInApp`); extracted so HiveRounds and HiveBeat share it.
- **HiveMind link (since 1.7.0):** `HubLink(config:)` asks the owner's Mac hub one question (`ping()` within 3 s, `ask(_:project:)` posts to `/api/run` and polls `/api/job`; a cancelled task throws `CancellationError`), and `HubEngine(link:)` wraps it as a `HiveAIEngine` named "HiveMind". `PairingSafe.load()/save(_:)/clear()` keep the hub pairing (`HubConfig`) in the shared Keychain group under account `hivemind-pairing`, so one pairing serves every Hive app.
- **HiveSearch (since 1.25.0):** `HiveSearchIndex`, `HiveWorkspaceScanner`, `ShelfDeliverable`, `SourceRegistry`, and `ExampleLibrary` (plus `swift run hive-search`) index workspace docs, deliverables, source citations, approved examples, and Hive feeds with `HiveLink` targets and strict `scope` filtering.
- **HivePattern (since 1.26.0):** `HivePattern` (plus `swift run hive-pattern scan`) detects repeated Swift UI/workflow implementations across apps, checks `hive-design` and `hive-kit` for existing shared blocks (`adoptExisting` vs `extractNew`), estimates migration cost, and flags isolated-app privacy boundaries.
- **App Group (since 1.30.0):** `AppGroup.folder(id, fallback:)` / `AppGroup.url(id, path, fallback:)` give the shared container an app and its widget read, and `JSONFileStore.appGroup(id, path, fallback:, coding:, protection:)` creates a store in it. With no container (unsigned or simulator build, Mac, no entitlement) `fallback` decides: `.none` (`nil`), `.applicationSupport`, or `.temporary`, so an app keeps the folder it used before. HivePattern `app-group-container` flags hand-built lookups.
- **JSON store (since 1.29.0):** `JSONFileStore<Value>` keeps one `Codable` value in one JSON file (`.applicationSupport("App/file.json")` or any URL, such as an App Group container): `load()` returns `nil` (or `load(default:)`) for a missing or corrupt file and never deletes it, `save(_:)` / `write(_:)` make the folder and write atomically, `protection:` sets iOS file protection, and `remove()` deletes the file. `JSONDefaultsStore<Value>(key:defaults:)` does the same under one `UserDefaults` key. `JSONCoding` picks the encoding (`.plain` = fresh `JSONEncoder`, so older files still read; `.readable` = ISO 8601 dates + sorted keys; snake-case keys). HivePattern `json-file-store` / `json-userdefaults-store` flag hand-rolled stores with `adoptExisting`.
- **TestFlight:** `scripts/testflight.sh <repo> <project> <name> [--dry-run]` and `scripts/ExportOptions.plist`.
- **App Store Connect check:** `python3 -I scripts/asc_check.py <repo>` registers the app's bundle ID if Apple does not have it and stops with setup steps when App Store Connect has no app record. `testflight.sh` runs it before every archive; run it the day a new Hive app's Xcode project is made.
- **TestFlight public link:** `python3 -I scripts/asc_public_link.py <repo> --group NAME --description TEXT --contact-from <bundle id> [--dry-run]` makes an external group with a public link, adds the newest processed build, and submits it to beta review. It copies the review contact and feedback email from another app only where missing.

## Architecture

```mermaid
flowchart LR
  App["Hive iOS & macOS Apps"] --> HiveKit["HiveKit (HTTP, GitHub, AI, Stores)"]
  App --> HivePass["HivePass (StoreKit 2 Entitlements)"]
  HiveKit --> Keychain["Shared Keychain & App Group"]
  HiveKit --> Tools["CLI Tools (hive-search, hive-pattern, hive-feed-check)"]
  Scripts["Release Scripts (testflight.sh, asc_check.py)"] --> App
```

## Use it

1. In Xcode: **File › Add Package Dependencies… › `https://github.com/ndabney562/hive-kit` › Up to Next Major from `1.0.0`**, then `import HiveKit`. In a Swift package: `.package(url: "https://github.com/ndabney562/hive-kit", from: "1.0.0")`.
2. For TestFlight: copy `scripts/ExportOptions.plist` to the app's `Config/`, and create the app's `scripts/testflight.sh`:

   ```sh
   #!/bin/sh
   exec sh "${HIVE_KIT:-../hive-kit}/scripts/testflight.sh" "$(cd "$(dirname "$0")/.." && pwd)" HiveRounds HiveRounds "$@"
   ```

3. For the "How to use" guide (`Guide.swift`): ship `Guide.json` (`{"cards": [{"id", "title", "steps", "screen", "changed", "welcome"?}]}`) in the app target; `hive-design` 1.7.0 draws it. In the app's Kit tests, list the screens and run the shared check:

   ```swift
   let url = URL(filePath: #filePath).deletingLastPathComponent()  // up to the repo root, then <App>/Guide.json
   let guide = try #require(Guide.load(try? Data(contentsOf: url)))
   #expect(GuideCoverage.problems(guide, screens: GuideScreen.allCases.map(\.rawValue)) == [])
   ```

## Change it

1. Make the change with a test, then run `swift test && sh scripts/testflight.test.sh && sh scripts/asc_check.test.sh && sh scripts/asc_public_link.test.sh`.
2. Tag a new version (`git tag 1.0.1 && git push --tags`) and bump each consuming app's package version in the same week.

<br/>

## Connected Projects

<table width="100%">
  <tr>
    <td width="50%" valign="top"><b>HiveDesign</b><br/><sub>Shared SwiftUI design tokens, icons & menu shell</sub><br/><a href="https://github.com/ndabney562/hive-design">Repository</a></td>
    <td width="50%" valign="top"><b>HiveMind AI (HiveTempo)</b><br/><sub>Landing page & docs for HiveMind AI (HiveTempo)</sub><br/><a href="https://ndabney562.github.io/hivetempo-site/"><b>Live</b></a> · <a href="https://github.com/ndabney562/hivetempo-site">Repository</a></td>
  </tr>
  <tr>
    <td width="50%" valign="top"><b>HiveMind (Phone App)</b><br/><sub>Phone-first PWA & Shortcuts AI router</sub><br/><a href="https://ndabney562.github.io/hivemind-app/"><b>Live</b></a> · <a href="https://github.com/ndabney562/hivemind-app">Repository</a></td>
    <td width="50%" valign="top"><b>HiveMind Studio</b><br/><sub>Public home for HiveMind Studio publishing</sub><br/><a href="https://ndabney562.github.io/hivemind-studio/"><b>Live</b></a> · <a href="https://github.com/ndabney562/hivemind-studio">Repository</a></td>
  </tr>
</table>

<br/>

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/ndabney562/ndabney562/main/assets/dividers/rule-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/ndabney562/ndabney562/main/assets/dividers/rule-light.svg">
  <img alt="" src="https://raw.githubusercontent.com/ndabney562/ndabney562/main/assets/dividers/rule-dark.svg" width="100%">
</picture>

<sub>Part of <a href="https://github.com/ndabney562">Noah Dabney (@ndabney562)</a> · Editorial Engineering Studio</sub>

</div>
