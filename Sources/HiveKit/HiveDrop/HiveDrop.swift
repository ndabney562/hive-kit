import Foundation

/// Protocol for Hive Drop job submission, status polling, and output downloads (enables UI-test fakes).
public protocol HiveDropProtocol: Sendable {
    func submit(service: String, files: [URL], options: [String: HiveDropJSONValue]) async throws -> String
    func resubmitLeadSheet(jobID: String, service: String, leadSheetURL: URL, revision: Int, options: [String: HiveDropJSONValue]) async throws
    func status(jobID: String, service: String) async throws -> HiveDropJobStatus
    func listJobs(service: String) async throws -> [HiveDropJobSummary]
    func download(jobID: String, service: String, to destinationDir: URL) async throws -> [URL]
}

/// Client for submitting and retrieving Mac-processed jobs through `My Drive/Hive Drop/<service>/`.
public struct HiveDrop: HiveDropProtocol, Sendable {
    private let client: DriveClient
    private let sender: String
    private let makeID: @Sendable () -> String
    private let now: @Sendable () -> Date

    public init(
        client: DriveClient,
        sender: String = "iphone",
        makeID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.client = client
        self.sender = sender
        self.makeID = makeID
        self.now = now
    }

    /// Uploads every input file first, then writes `job.json` last so the Mac dispatcher never reads a partial upload.
    public func submit(service: String, files: [URL], options: [String: HiveDropJSONValue] = [:]) async throws -> String {
        let svc = try HiveDropPath.safeComponent(service)
        let jobID = try HiveDropPath.safeComponent(makeID())
        let folder = try HiveDropPath.safeFolder("\(svc)/inbox/\(jobID)")
        var inputNames: [String] = []
        for url in files {
            let name = try HiveDropPath.safeComponent(url.lastPathComponent)
            let data = try Data(contentsOf: url)
            try await client.upload(name: name, data: data, folder: folder)
            inputNames.append(name)
        }
        let manifest = HiveDropJobManifest(
            service: svc,
            jobID: jobID,
            createdAt: Self.iso(now()),
            sender: sender,
            inputs: inputNames,
            options: options,
            revision: 1
        )
        let encoded = try Self.encodeManifest(manifest)
        try await client.upload(name: "job.json", data: encoded, folder: folder)
        return jobID
    }

    /// Uploads a reviewed `leadsheet.musicxml` with incremented `revision`, writing `job.json` last.
    public func resubmitLeadSheet(
        jobID: String,
        service: String,
        leadSheetURL: URL,
        revision: Int,
        options: [String: HiveDropJSONValue] = [:]
    ) async throws {
        let svc = try HiveDropPath.safeComponent(service)
        let jid = try HiveDropPath.safeComponent(jobID)
        let folder = try HiveDropPath.safeFolder("\(svc)/inbox/\(jid)")
        let data = try Data(contentsOf: leadSheetURL)
        try await client.upload(name: "leadsheet.musicxml", data: data, folder: folder)
        let manifest = HiveDropJobManifest(
            service: svc,
            jobID: jid,
            createdAt: Self.iso(now()),
            sender: sender,
            inputs: ["leadsheet.musicxml"],
            options: options,
            revision: max(2, revision)
        )
        let encoded = try Self.encodeManifest(manifest)
        try await client.upload(name: "job.json", data: encoded, folder: folder)
    }

    public func status(jobID: String, service: String) async throws -> HiveDropJobStatus {
        let svc = try HiveDropPath.safeComponent(service)
        let jid = try HiveDropPath.safeComponent(jobID)

        if try await containsFolder(jid, in: "\(svc)/outbox") {
            let res = try await readResult(folder: "\(svc)/outbox/\(jid)")
            if res.status == "needs_review" {
                return .needsReview(outputs: res.outputs, notes: res.notes)
            }
            return .done(outputs: res.outputs, notes: res.notes)
        }
        if try await containsFolder(jid, in: "\(svc)/failed") {
            let res = try await readResult(folder: "\(svc)/failed/\(jid)")
            return .failed(reason: res.error ?? "Job failed")
        }
        if try await containsFolder(jid, in: "\(svc)/working") {
            return .working
        }
        if try await containsFolder(jid, in: "\(svc)/inbox") {
            return .waiting
        }
        throw HiveDropError.jobNotFound(jid)
    }

    public func listJobs(service: String) async throws -> [HiveDropJobSummary] {
        let svc = try HiveDropPath.safeComponent(service)
        var seen = Set<String>()
        var results: [HiveDropJobSummary] = []

        for bucket in ["outbox", "failed", "working", "inbox"] {
            let items = (try? await client.list(folder: try HiveDropPath.safeFolder("\(svc)/\(bucket)"))) ?? []
            for item in items where item.isFolder {
                guard seen.insert(item.name).inserted else { continue }
                if let st = try? await status(jobID: item.name, service: svc) {
                    results.append(HiveDropJobSummary(id: item.name, service: svc, status: st))
                }
            }
        }
        return results
    }

    public func download(jobID: String, service: String, to destinationDir: URL) async throws -> [URL] {
        let svc = try HiveDropPath.safeComponent(service)
        let jid = try HiveDropPath.safeComponent(jobID)
        let res = try await readResult(folder: "\(svc)/outbox/\(jid)")
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        var urls: [URL] = []
        for output in res.outputs {
            let safeName = try HiveDropPath.safeComponent(output)
            let remotePath = try HiveDropPath.join("\(svc)/outbox/\(jid)", safeName)
            let data = try await client.download(path: remotePath)
            let localURL = destinationDir.appendingPathComponent(safeName)
            try data.write(to: localURL, options: .atomic)
            urls.append(localURL)
        }
        return urls
    }

    private func containsFolder(_ name: String, in relativeFolder: String) async throws -> Bool {
        let safe = try HiveDropPath.safeFolder(relativeFolder)
        let items = try await client.list(folder: safe)
        return items.contains { $0.isFolder && $0.name == name }
    }

    private func readResult(folder: String) async throws -> HiveDropResult {
        let path = try HiveDropPath.join(folder, "result.json")
        let data = try await client.download(path: path)
        return try JSONDecoder().decode(HiveDropResult.self, from: data)
    }

    private static func encodeManifest(_ manifest: HiveDropJobManifest) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(manifest)
    }

    private static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }
}
