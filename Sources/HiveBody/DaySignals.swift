import Foundation

/// How a field's value was obtained. `missing` is never filled in with a guess.
public enum Confidence: String, Codable, Sendable { case measured, proxied, missing }

/// One value plus where it came from and when it was last updated.
public struct Field<T: Codable & Sendable & Equatable>: Codable, Sendable, Equatable {
    public var value: T?
    public var confidence: Confidence
    public var updated: Date

    public init(value: T?, confidence: Confidence, updated: Date) {
        self.value = value
        self.confidence = confidence
        self.updated = updated
    }

    public static var missing: Field { Field(value: nil, confidence: .missing, updated: .distantPast) }

    /// Newest non-missing value wins; a missing field never overwrites a present one.
    mutating func merge(_ other: Field) {
        guard other.confidence != .missing, other.value != nil else { return }
        if confidence == .missing || value == nil || other.updated > updated { self = other }
    }
}

/// One person's summary for one local day. Raw samples never live here.
public struct DaySignals: Codable, Sendable, Equatable {
    /// Local day, `yyyy-MM-dd`.
    public var day: String
    public var sleepHours: Field<Double> = .missing
    public var sleepStartHour: Field<Double> = .missing
    public var steps: Field<Double> = .missing
    public var activeMinutes: Field<Double> = .missing
    public var workout: Field<Bool> = .missing
    public var workHours: Field<Double> = .missing
    public var longestNoBreakMinutes: Field<Double> = .missing
    public var lateNight: Field<Bool> = .missing

    public init(day: String) { self.day = day }

    /// Merges another device's summary for the same day, field by field.
    public mutating func merge(_ other: DaySignals) {
        sleepHours.merge(other.sleepHours)
        sleepStartHour.merge(other.sleepStartHour)
        steps.merge(other.steps)
        activeMinutes.merge(other.activeMinutes)
        workout.merge(other.workout)
        workHours.merge(other.workHours)
        longestNoBreakMinutes.merge(other.longestNoBreakMinutes)
        lateNight.merge(other.lateNight)
    }
}
