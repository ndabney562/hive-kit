import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Security)
import Security
#endif

/// Minimal Google Drive surface required by `HiveDrop`.
public protocol DriveClient: Sendable {
    func list(folder: String) async throws -> [DriveItem]
    func upload(name: String, data: Data, folder: String) async throws
    func download(path: String) async throws -> Data
}

/// Validates and normalizes paths so every Hive Drop operation stays strictly inside `Hive Drop/`.
public enum HiveDropPath {
    public static let root = "Hive Drop"

    public static func safeFolder(_ relative: String) throws -> String {
        let trimmed = relative.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let parts = trimmed.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return root }
        for part in parts {
            if part == "." || part == ".." || part.contains("\\") {
                throw HiveDropError.invalidPath(relative)
            }
        }
        if parts.first == root {
            return parts.joined(separator: "/")
        }
        return ([root] + parts).joined(separator: "/")
    }

    public static func safeComponent(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains("\\"), trimmed != ".", trimmed != ".." else {
            throw HiveDropError.invalidPath(name)
        }
        return trimmed
    }

    public static func join(_ folder: String, _ name: String) throws -> String {
        let base = try safeFolder(folder)
        let leaf = try safeComponent(name)
        return "\(base)/\(leaf)"
    }
}

/// Token store for Google Drive OAuth access tokens (Keychain on Apple platforms, in-memory fallback on Linux).
public final class HiveDropTokenStore: @unchecked Sendable {
    private let service: String
    private let account: String
    private let lock = NSLock()
    private var memoryToken: String?

    public init(service: String = "com.noahdabney.hivedrop", account: String = "google-drive") {
        self.service = service
        self.account = account
    }

    public func read() -> String? {
        #if canImport(Security)
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data {
            return String(data: data, encoding: .utf8)
        }
        return nil
        #else
        lock.lock(); defer { lock.unlock() }
        return memoryToken
        #endif
    }

    public func write(_ token: String?) {
        #if canImport(Security)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        guard let token, let data = token.data(using: .utf8) else {
            SecItemDelete(base as CFDictionary)
            return
        }
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            SecItemAdd(add as CFDictionary, nil)
        }
        #else
        lock.lock(); defer { lock.unlock() }
        memoryToken = token
        #endif
    }
}

/// Google Drive REST v3 client scoped strictly under `My Drive/Hive Drop/`.
public final class GoogleDriveClient: DriveClient, @unchecked Sendable {
    private let apiHost: String
    private let tokenStore: HiveDropTokenStore
    private let session: URLSession

    public init(
        apiHost: String = "www.googleapis.com",
        tokenStore: HiveDropTokenStore = HiveDropTokenStore(),
        session: URLSession = .shared
    ) {
        self.apiHost = apiHost
        self.tokenStore = tokenStore
        self.session = session
    }

    private func endpoint(path: String, query: [URLQueryItem] = []) -> URL {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = apiHost
        comps.path = path
        if !query.isEmpty { comps.queryItems = query }
        return comps.url!
    }

    public func list(folder: String) async throws -> [DriveItem] {
        let normalized = try HiveDropPath.safeFolder(folder)
        guard let token = tokenStore.read(), !token.isEmpty else { throw HiveDropError.unauthenticated }
        guard let folderID = try await resolveFolderID(path: normalized, createIfMissing: false, token: token) else {
            return []
        }
        let url = endpoint(path: "/drive/v3/files", query: [
            URLQueryItem(name: "q", value: "'\(folderID)' in parents and trashed = false"),
            URLQueryItem(name: "fields", value: "files(id,name,mimeType)"),
            URLQueryItem(name: "pageSize", value: "200"),
        ])
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        try Self.check(resp, data: data)
        struct Resp: Decodable { struct F: Decodable { let id: String; let name: String; let mimeType: String }; let files: [F] }
        let decoded = try JSONDecoder().decode(Resp.self, from: data)
        return decoded.files.map {
            DriveItem(name: $0.name, path: "\(normalized)/\($0.name)", isFolder: $0.mimeType == "application/vnd.google-apps.folder")
        }
    }

    public func upload(name: String, data: Data, folder: String) async throws {
        let normalized = try HiveDropPath.safeFolder(folder)
        let leaf = try HiveDropPath.safeComponent(name)
        guard let token = tokenStore.read(), !token.isEmpty else { throw HiveDropError.unauthenticated }
        guard let parentID = try await resolveFolderID(path: normalized, createIfMissing: true, token: token) else {
            throw HiveDropError.transport("Unable to resolve Drive folder \(normalized)")
        }
        let boundary = "HiveDrop-\(UUID().uuidString)"
        let meta = try JSONSerialization.data(withJSONObject: ["name": leaf, "parents": [parentID]])
        var body = Data()
        body.append("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".data(using: .utf8)!)
        body.append(meta)
        body.append("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".data(using: .utf8)!)
        body.append(data)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        let url = endpoint(path: "/upload/drive/v3/files", query: [URLQueryItem(name: "uploadType", value: "multipart")])
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let (respData, resp) = try await session.data(for: req)
        try Self.check(resp, data: respData)
    }

    public func download(path: String) async throws -> Data {
        let normalized = try HiveDropPath.safeFolder(path)
        let parts = normalized.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { throw HiveDropError.invalidPath(path) }
        let folder = parts.dropLast().joined(separator: "/")
        let name = parts.last!
        guard let token = tokenStore.read(), !token.isEmpty else { throw HiveDropError.unauthenticated }
        guard let parentID = try await resolveFolderID(path: folder, createIfMissing: false, token: token),
              let fileID = try await findChildID(name: name, parentID: parentID, folderOnly: false, token: token) else {
            throw HiveDropError.jobNotFound(path)
        }
        let url = endpoint(path: "/drive/v3/files/\(fileID)", query: [URLQueryItem(name: "alt", value: "media")])
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        try Self.check(resp, data: data)
        return data
    }

    private func resolveFolderID(path: String, createIfMissing: Bool, token: String) async throws -> String? {
        let parts = path.split(separator: "/").map(String.init)
        var parentID = "root"
        for part in parts {
            if let existing = try await findChildID(name: part, parentID: parentID, folderOnly: true, token: token) {
                parentID = existing
            } else if createIfMissing {
                parentID = try await createFolder(name: part, parentID: parentID, token: token)
            } else {
                return nil
            }
        }
        return parentID
    }

    private func findChildID(name: String, parentID: String, folderOnly: Bool, token: String) async throws -> String? {
        let escaped = name.replacingOccurrences(of: "'", with: "\\'")
        var q = "name = '\(escaped)' and '\(parentID)' in parents and trashed = false"
        if folderOnly { q += " and mimeType = 'application/vnd.google-apps.folder'" }
        let url = endpoint(path: "/drive/v3/files", query: [
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "fields", value: "files(id)"),
        ])
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        try Self.check(resp, data: data)
        struct Resp: Decodable { struct F: Decodable { let id: String }; let files: [F] }
        return try JSONDecoder().decode(Resp.self, from: data).files.first?.id
    }

    private func createFolder(name: String, parentID: String, token: String) async throws -> String {
        let url = endpoint(path: "/drive/v3/files", query: [URLQueryItem(name: "fields", value: "id")])
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "name": name,
            "mimeType": "application/vnd.google-apps.folder",
            "parents": [parentID],
        ])
        let (data, resp) = try await session.data(for: req)
        try Self.check(resp, data: data)
        struct Resp: Decodable { let id: String }
        return try JSONDecoder().decode(Resp.self, from: data).id
    }

    private static func check(_ resp: URLResponse, data: Data) throws {
        guard let http = resp as? HTTPURLResponse else { throw HiveDropError.transport("Invalid HTTP response") }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw HiveDropError.transport("Drive HTTP \(http.statusCode): \(body.prefix(160))")
        }
    }
}
