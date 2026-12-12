// swift-tools-version: 6.0
import PackageDescription

// The Hive apps' shared logic (Noah, 2026-11-07: one Hive framework): HTTP transport, the read-only GitHub client and
// its device-flow sign-in. Foundation only, so `swift test` runs on a Mac and on Linux. The look lives in hive-design.
let package = Package(
    name: "HiveKit",
    platforms: [.iOS("27.0"), .macOS("27.0")],
    products: [
        .library(name: "HiveKit", targets: ["HiveKit"]),
        // Paid add-ons (HiveBeat, HiveStudio, HiveRounds and bundles): StoreKit 2 entitlements, no server, no third party.
        // Its views (locked card, paywall sheet) live in hive-design.
        .library(name: "HivePass", targets: ["HivePass"]),
        // Body signals (biometrics phase 1): per-person daily summary, baselines, rules. No UI, Foundation only.
        .library(name: "HiveBody", targets: ["HiveBody"]),
    ],
    targets: [
        .target(name: "HiveKit"),
        .executableTarget(name: "hive-feed-check", dependencies: ["HiveKit"]),
        .executableTarget(name: "hive-link-check", dependencies: ["HiveKit"]),
        .executableTarget(name: "hive-pattern", dependencies: ["HiveKit"]),
        .executableTarget(name: "hive-search", dependencies: ["HiveKit"]),
        .executableTarget(name: "hive-voice", dependencies: ["HiveKit"]),
        .target(name: "HivePass"),
        .target(name: "HiveBody"),
        .testTarget(name: "HiveBodyTests", dependencies: ["HiveBody"]),
        .testTarget(name: "HiveKitTests", dependencies: ["HiveKit"]),
        .testTarget(name: "HivePassTests", dependencies: ["HivePass"],
                    resources: [.copy("Hive.storekit")]),
    ]
)
