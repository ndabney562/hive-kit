import Foundation

/// A user-submitted problem report from any Hive app (Hive build 7, 2026-12-06): note, optional screenshot, app
/// name, version, and app state, converted into a task payload (`HiveProblemTask`) for the existing plan / feed path.
public struct HiveProblemReport: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var app: String
    public var version: String
    public var note: String
    public var screenshotData: Data?
    public var appState: [String: String]
    public var createdAt: Date

    public init(id: UUID = UUID(), app: String, version: String, note: String,
                screenshotData: Data? = nil, appState: [String: String] = [:], createdAt: Date = Date()) {
        self.id = id
        self.app = app
        self.version = version
        self.note = note
        self.screenshotData = screenshotData
        self.appState = appState
        self.createdAt = createdAt
    }

    /// The note with leading and trailing whitespace trimmed.
    public var trimmedNote: String {
        note.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The user-facing app name (`HiveApp.shown`).
    public var displayAppName: String {
        HiveApp.shown(app.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// True when both `app` and `note` are non-empty after trimming.
    public var isValid: Bool {
        !app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !trimmedNote.isEmpty
    }

    /// Builds a task payload compatible with `TempoSummary.Task` / `HiveLink.tempoTask` (`<slug>-YYYY-MM-DD`).
    public func asTask(screenshotFilename: String? = nil, calendar: Calendar = .current) -> HiveProblemTask {
        let appLabel = displayAppName.isEmpty ? "Hive" : displayAppName
        let ver = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let header = ver.isEmpty ? appLabel : "\(appLabel) \(ver)"
        let firstLine = trimmedNote.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let summary = Self.truncate(firstLine, limit: 72)
        let title = summary.isEmpty ? "[Bug: \(header)]" : "[Bug: \(header)] \(summary)"

        var detailLines = [trimmedNote]
        if !appState.isEmpty {
            let stateText = appState.keys.sorted().map { "\($0)=\(appState[$0] ?? "")" }.joined(separator: ", ")
            detailLines.append("State: \(stateText)")
        }
        if let screenshotFilename {
            detailLines.append("Screenshot: \(screenshotFilename)")
        }

        let unique = String(id.uuidString.prefix(8)).lowercased()
        let prefix = summary.isEmpty ? "fix-\(appLabel)" : "fix-\(appLabel)-\(summary)"
        let slug = Self.slugify(prefix)
        let day = Self.dayString(createdAt, calendar: calendar)
        let suffix = "-\(unique)-\(day)"
        let maxSlug = max(1, 120 - suffix.count)
        let taskID = "\(String(slug.prefix(maxSlug)))\(suffix)"

        return HiveProblemTask(
            id: taskID,
            title: title,
            detail: detailLines.joined(separator: "\n"),
            app: app,
            version: version,
            screenshotFilename: screenshotFilename,
            createdAt: createdAt
        )
    }

    static func truncate(_ text: String, limit: Int) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count > limit else { return clean }
        return String(clean.prefix(max(1, limit - 1))).trimmingCharacters(in: .whitespaces) + "…"
    }

    static func slugify(_ raw: String) -> String {
        var out = ""
        var prevDash = false
        for ch in raw.lowercased() {
            if ch.isASCII && (ch.isLowercase || ch.isNumber) {
                out.append(ch)
                prevDash = false
            } else if !prevDash && !out.isEmpty {
                out.append("-")
                prevDash = true
            }
        }
        while out.last == "-" { out.removeLast() }
        return out.isEmpty ? "problem" : out
    }

    static func dayString(_ date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }
}

/// A problem report formatted as a plan task (`id` compatible with `HiveLink.tempoTask`).
public struct HiveProblemTask: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var detail: String
    public var app: String
    public var version: String
    public var screenshotFilename: String?
    public var createdAt: Date

    public init(id: String, title: String, detail: String, app: String, version: String,
                screenshotFilename: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.detail = detail
        self.app = app
        self.version = version
        self.screenshotFilename = screenshotFilename
        self.createdAt = createdAt
    }

    /// Representation matching `TempoSummary.Task` for feed/plan interoperability.
    public var summaryTask: TempoSummary.Task {
        TempoSummary.Task(title: title, until: nil, at: nil, id: id)
    }
}

public enum HiveProblemError: Error, Equatable, Sendable {
    case emptyApp
    case emptyNote
}

/// Destination for submitted problem reports (e.g. on-device plan queue or local App Group store).
public protocol HiveProblemSink: Sendable {
    func submit(_ report: HiveProblemReport) async throws -> HiveProblemTask
}

/// Serializes read-modify-write access per standardized folder path across `HiveProblemReportStore` instances.
private final class ProblemStoreLockRegistry: @unchecked Sendable {
    static let shared = ProblemStoreLockRegistry()
    private let registryLock = NSLock()
    private var folderLocks: [String: NSLock] = [:]

    func withLock<T>(for folder: URL, _ body: () throws -> T) rethrows -> T {
        let key = folder.standardizedFileURL.path
        let folderLock: NSLock = registryLock.withLock {
            if let existing = folderLocks[key] { return existing }
            let created = NSLock()
            folderLocks[key] = created
            return created
        }
        return try folderLock.withLock(body)
    }
}

/// Persists submitted problem reports via `JSONFileStore` (`problem-reports.json`) and optional screenshots in
/// `problem-screenshots/` inside `folder`.
public struct HiveProblemReportStore: HiveProblemSink, Sendable {
    public let folder: URL
    private let fileStore: JSONFileStore<[HiveProblemTask]>

    public init(folder: URL, protection: JSONFileStore<[HiveProblemTask]>.Protection = .untilFirstUnlock) {
        self.folder = folder
        self.fileStore = JSONFileStore(
            url: folder.appendingPathComponent("problem-reports.json"),
            coding: .readable,
            protection: protection
        )
    }

    public var screenshotsFolder: URL {
        folder.appendingPathComponent("problem-screenshots", isDirectory: true)
    }

    public func screenshotURL(filename: String) -> URL {
        screenshotsFolder.appendingPathComponent(filename)
    }

    public func load() -> [HiveProblemTask] {
        ProblemStoreLockRegistry.shared.withLock(for: folder) {
            fileStore.load(default: [])
        }
    }

    public func submit(_ report: HiveProblemReport) async throws -> HiveProblemTask {
        guard !report.app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw HiveProblemError.emptyApp
        }
        guard !report.trimmedNote.isEmpty else {
            throw HiveProblemError.emptyNote
        }

        var filename: String?
        if let data = report.screenshotData, !data.isEmpty {
            try FileManager.default.createDirectory(at: screenshotsFolder, withIntermediateDirectories: true)
            let name = "\(report.id.uuidString.lowercased()).png"
            try data.write(to: screenshotURL(filename: name), options: .atomic)
            filename = name
        }

        let task = report.asTask(screenshotFilename: filename)
        try ProblemStoreLockRegistry.shared.withLock(for: folder) {
            var existing = fileStore.load(default: [])
            existing.append(task)
            try fileStore.save(existing)
        }
        return task
    }
}
