# Studio on the iPhone (design, 2026-12-01)

Noah, 2026-12-01: Studio must show per-post numbers on each platform, suggest SEO automatically, look like the vidIQ
app, and "not be dependent on my Mac". He picked option A: HiveGrind talks to the platforms itself, $0, no server.
Approved look: the Design canvas "Studio redesign mockup" (Home, Posts, Post detail, Optimize, Research, Menu; real
platform logos).

## Parts

| Part | Where | What |
|---|---|---|
| `StudioPlatform`, `StudioAccount`, `StudioPostStats`, `StudioReport` | hive-kit `Studio/StudioModels.swift` | One shape for every platform's numbers. |
| `StudioVault` | hive-kit `Studio/StudioVault.swift` | Where tokens live. On Apple systems: Keychain, service `hivemind-studio`, access group `<team>.com.noahdabney.hive`, `kSecAttrSynchronizable` on (iCloud Keychain, end-to-end encrypted), so every Hive app on his devices reads the same items. Item names are the Mac's (`HiveMind/hivemindcore/studio/keychain.py`). |
| `StudioTokens` | hive-kit `Studio/StudioTokens.swift` | Short-lived access tokens from the stored refresh tokens, the same calls as `connections.token` on the Mac. |
| `StudioReader` | hive-kit `Studio/StudioReader.swift` | Per-platform reads, ported from `insights.py` (same endpoints, metric names and "missing" lists). |
| `StudioSEO` | hive-kit `Studio/StudioSEO.swift` | Keyword ideas from YouTube's search suggestions (free; a rank, not a search count), a score per title or caption, and a rewrite from `HiveAI` (on-device model first, so $0). |
| Screens | hive-tempo `StudioScreens.swift` | The approved mockup, on hive-design tokens. |

The repo is public: no token, client secret or account id goes into code, tests or docs. Tests use made-up ids.

## Getting the tokens onto the iPhone (one time)

Built 2026-12-05. The 12-01 plan (the Mac app reads one login-keychain item) cannot work: a sandboxed Mac
Catalyst app only sees the data protection keychain (probe: errSecItemNotFound). So `hivemind studio send-to-phone`
(Mac, Terminal only) writes the accounts and the credential items the phone uses as one owner-only (0600) JSON file,
`studio-handover.json`, in the real ~/Library/Application Support/HiveTempo, the one folder the sandboxed app may
use, and opens the HiveMind AI Mac app. The app (`StudioHandOver` in HiveStudioKit) writes each entry as a synced
item in the shared access group, deletes the file and writes `studio-handover-done.json`; the command waits up to
180 s, then deletes the file either way (the background loop deletes a leftover after 5 minutes). No Keychain prompt,
no clipboard, nothing in a log. From then on the iPhone has every account, with no Mac running.

## TikTok and Pinterest rotate refresh tokens

TikTok issues a new refresh token at each refresh and the old one stops working (`connections.py`). Two refreshers
(Mac launchd job and iPhone) would lock each other out. Rule: after `send-to-phone`, the synced item is the one
current token; the iPhone owns TikTok and Pinterest refreshes and writes each new token back to it. From the first
send the Mac refuses TikTok and Pinterest refreshes (flag `phone-owns-rotating`), and the import never overwrites a
rotating token the phone already holds.
YouTube (Google refresh tokens don't rotate) and Meta (Page tokens don't expire) are safe on both.

## SEO numbers

The mockup showed monthly search counts as samples. Free sources give a popularity rank, not counts; the screens say
"popular search" with a rank instead of inventing a number. Real counts need a paid keyword API: a "Needs your OK"
for Noah, not part of this build.

## Done means

On the simulator, each screen matches the mockup with real numbers for at least one brand, checked by screenshot.
