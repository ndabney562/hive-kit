import Foundation

/// Minimal JSON value for Hive Drop `job.json` options.
public enum HiveDropJSONValue: Codable, Equatable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else { throw DecodingError.typeMismatch(HiveDropJSONValue.self, .init(codingPath: decoder.codingPath, debugDescription: "Unsupported JSON value")) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .bool(let b): try c.encode(b)
        case .null: try c.encodeNil()
        }
    }
}

public struct DriveItem: Equatable, Sendable {
    public let name: String
    public let path: String
    public let isFolder: Bool

    public init(name: String, path: String, isFolder: Bool) {
        self.name = name
        self.path = path
        self.isFolder = isFolder
    }
}

public struct HiveDropJobManifest: Codable, Equatable, Sendable {
    public let schema: Int
    public let service: String
    public let jobID: String
    public let createdAt: String
    public let sender: String
    public let inputs: [String]
    public let options: [String: HiveDropJSONValue]
    public let revision: Int

    public init(
        schema: Int = 1,
        service: String,
        jobID: String,
        createdAt: String,
        sender: String,
        inputs: [String],
        options: [String: HiveDropJSONValue] = [:],
        revision: Int = 1
    ) {
        self.schema = schema
        self.service = service
        self.jobID = jobID
        self.createdAt = createdAt
        self.sender = sender
        self.inputs = inputs
        self.options = options
        self.revision = revision
    }

    enum CodingKeys: String, CodingKey {
        case schema, service, sender, inputs, options, revision
        case jobID = "job_id"
        case createdAt = "created_at"
    }
}

public struct HiveDropResult: Codable, Equatable, Sendable {
    public let schema: Int
    public let jobID: String
    public let status: String
    public let finishedAt: String
    public let outputs: [String]
    public let notes: [String]
    public let error: String?

    public init(
        schema: Int = 1,
        jobID: String,
        status: String,
        finishedAt: String,
        outputs: [String] = [],
        notes: [String] = [],
        error: String? = nil
    ) {
        self.schema = schema
        self.jobID = jobID
        self.status = status
        self.finishedAt = finishedAt
        self.outputs = outputs
        self.notes = notes
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case schema, status, outputs, notes, error
        case jobID = "job_id"
        case finishedAt = "finished_at"
    }
}

public enum HiveDropJobStatus: Equatable, Sendable {
    case waiting
    case working
    case needsReview(outputs: [String], notes: [String])
    case done(outputs: [String], notes: [String])
    case failed(reason: String)
}

public struct HiveDropJobSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let service: String
    public let status: HiveDropJobStatus

    public init(id: String, service: String, status: HiveDropJobStatus) {
        self.id = id
        self.service = service
        self.status = status
    }
}

public enum HiveDropError: Error, Equatable, LocalizedError, Sendable {
    case invalidPath(String)
    case jobNotFound(String)
    case notReady(String)
    case unauthenticated
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPath(let p): "Path escapes Hive Drop root: \(p)"
        case .jobNotFound(let id): "Job not found: \(id)"
        case .notReady(let msg): msg
        case .unauthenticated: "Sign in with Google Drive to use Hive Drop."
        case .transport(let msg): msg
        }
    }
}
