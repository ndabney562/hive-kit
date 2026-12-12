import Foundation

/// The person's own switches and decisions. Stored beside the summaries and erased with them.
public struct BodyChoices: Codable, Equatable, Sendable {
    public var mutedKinds: Set<NudgeKind>
    /// Day -> big actions the person declined that day (not asked again that day).
    public var declinedBig: [String: Set<String>]
    public var aiConsentedForWhy: Bool

    public init(mutedKinds: Set<NudgeKind> = [], declinedBig: [String: Set<String>] = [:],
                aiConsentedForWhy: Bool = false) {
        self.mutedKinds = mutedKinds; self.declinedBig = declinedBig; self.aiConsentedForWhy = aiConsentedForWhy
    }
}

/// Local JSON files, one per day, in a folder the app chooses (the app group). Never raw samples.
public actor BodyStore {
    private let directory: URL
    private let fm = FileManager.default

    public init(directory: URL) { self.directory = directory }

    private func dayURL(_ day: String) -> URL { directory.appendingPathComponent("day-\(day).json") }
    private var choicesURL: URL { directory.appendingPathComponent("choices.json") }

    public func save(_ incoming: DaySignals) throws {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var merged = incoming
        if let data = try? Data(contentsOf: dayURL(incoming.day)),
           var existing = try? JSONDecoder().decode(DaySignals.self, from: data) {
            existing.merge(incoming)
            merged = existing
        }
        try JSONEncoder().encode(merged).write(to: dayURL(incoming.day), options: .atomic)
    }

    /// The most recent `days` summaries, oldest first.
    public func recent(days: Int) throws -> [DaySignals] {
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
        let all = names.filter { $0.hasPrefix("day-") && $0.hasSuffix(".json") }.compactMap { name -> DaySignals? in
            (try? Data(contentsOf: directory.appendingPathComponent(name))).flatMap {
                try? JSONDecoder().decode(DaySignals.self, from: $0)
            }
        }
        return Array(all.sorted { $0.day < $1.day }.suffix(days))
    }

    public func loadChoices() throws -> BodyChoices {
        guard let data = try? Data(contentsOf: choicesURL) else { return BodyChoices() }
        return try JSONDecoder().decode(BodyChoices.self, from: data)
    }

    public func saveChoices(_ c: BodyChoices) throws {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(c).write(to: choicesURL, options: .atomic)
    }

    /// "Delete body data": removes every summary and choice this store holds.
    public func eraseAll() throws {
        if fm.fileExists(atPath: directory.path) { try fm.removeItem(at: directory) }
    }
}
