import Foundation
import Synchronization
#if canImport(Security)
import Security
#endif

/// Where Studio's tokens live (docs/studio-phone.md). Item names are the Mac's (HiveMind keychain.py), e.g.
/// "google-oauth-client" ("id|secret"), "youtube-refresh:<channel>", "meta-page:<page>", "tiktok-client",
/// "tiktok-token:<open id>", "pinterest-client", "pinterest-token:<user>", plus "studio-accounts" (JSON list).
public protocol StudioVault: Sendable {
    func get(_ item: String) -> String?
    func put(_ item: String, _ value: String) throws
}

extension StudioVault {
    /// An "a|b" item (client id and secret) as a pair.
    public func pair(_ item: String) -> (String, String)? {
        guard let v = get(item), let bar = v.firstIndex(of: "|") else { return nil }
        return (String(v[..<bar]), String(v[v.index(after: bar)...]))
    }

    /// The accounts the phone knows, written by the one-time hand-over from the Mac.
    public func accounts() -> [StudioAccount] {
        guard let v = get("studio-accounts"), let data = v.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([StudioAccount].self, from: data)) ?? []
    }
}

/// In memory: tests and previews.
public final class MemoryStudioVault: StudioVault {
    private let items: Mutex<[String: String]>

    public init(_ items: [String: String] = [:]) {
        self.items = Mutex(items)
    }

    public func get(_ item: String) -> String? { items.withLock { $0[item] } }

    public func put(_ item: String, _ value: String) throws { items.withLock { $0[item] = value } }
}

#if canImport(Security)
/// The Keychain, synced through iCloud Keychain so every Hive app on Noah's devices reads the same items.
public struct KeychainStudioVault: StudioVault {
    public static let service = "hivemind-studio"
    public let accessGroup: String?

    /// `accessGroup`: "<team id>.com.noahdabney.hive" in the apps; nil uses the app's default group.
    public init(accessGroup: String?) {
        self.accessGroup = accessGroup
    }

    private func query(_ item: String) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: Self.service,
                                kSecAttrAccount as String: item,
                                kSecAttrSynchronizable as String: kCFBooleanTrue as Any,
                                kSecUseDataProtectionKeychain as String: true]
        if let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
        return q
    }

    public func get(_ item: String) -> String? {
        var q = query(item)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func put(_ item: String, _ value: String) throws {
        let data = Data(value.utf8)
        let change: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query(item) as CFDictionary, change as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw KeychainError(status: status) }
        var add = query(item)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let added = SecItemAdd(add as CFDictionary, nil)
        if added == errSecDuplicateItem {  // another process added it between the two calls
            let retry = SecItemUpdate(query(item) as CFDictionary, change as CFDictionary)
            guard retry == errSecSuccess else { throw KeychainError(status: retry) }
            return
        }
        guard added == errSecSuccess else { throw KeychainError(status: added) }
    }
}
#endif
