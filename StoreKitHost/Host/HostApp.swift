import SwiftUI

/// An empty app that only hosts `HostTests`: StoreKit Testing (`SKTestSession`) refuses a test process that is not
/// inside an app with a bundle ID, so the package's StoreKit tests run here, on the iOS simulator. Never shipped.
@main
struct StoreKitHostApp: App {
    var body: some Scene {
        WindowGroup { Text("HiveEntitlements StoreKit test host") }
    }
}
