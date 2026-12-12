import Foundation

/// A place body or behaviour signals come from (HealthKit, Mac idle time, later Fitbit). Slots, not UI.
public protocol SignalSource: Sendable {
    var id: String { get }
    func isAvailable() async -> Bool
    /// Summary for a local day (`yyyy-MM-dd`); fields the source cannot know stay `.missing`.
    func signals(for day: String) async throws -> DaySignals
}
