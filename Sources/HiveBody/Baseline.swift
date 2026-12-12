import Foundation

public enum Band: String, Codable, Sendable { case usual, aBitOff, clearlyOff, unknown }

public enum Metric: String, CaseIterable, Codable, Sendable { case sleepHours, steps, activeMinutes, workHours }

public enum LearnStatus: Equatable, Sendable {
    case warmingUp(daysHave: Int)
    case learned
}

/// A person's own normal: median and spread over their last 21 days. Missing days are skipped, never counted as zero.
public struct Baseline: Sendable {
    public static let windowDays = 21
    public static let learnedAfterDays = 10
    public static let weekdayAdjustAfterDays = 42

    private let all: [DaySignals]        // every day given, oldest first
    private let window: [DaySignals]     // the most recent 21

    public init(days: [DaySignals]) {
        all = days.sorted { $0.day < $1.day }
        window = Array(all.suffix(Baseline.windowDays))
    }

    /// True once six weeks of days exist; only then is a same-weekday comparison used.
    public var usesWeekdayAdjust: Bool { all.count >= Baseline.weekdayAdjustAfterDays }

    static func value(_ d: DaySignals, _ m: Metric) -> Double? {
        switch m {
        case .sleepHours: d.sleepHours.value
        case .steps: d.steps.value
        case .activeMinutes: d.activeMinutes.value
        case .workHours: d.workHours.value
        }
    }

    private func values(_ m: Metric, in days: [DaySignals]) -> [Double] { days.compactMap { Baseline.value($0, m) } }

    public func status(_ m: Metric) -> LearnStatus {
        let n = values(m, in: window).count
        return n >= Baseline.learnedAfterDays ? .learned : .warmingUp(daysHave: n)
    }

    /// The person's usual (median over the last 21 days) once learned; nil while warming up.
    public func usual(_ m: Metric, weekday: Int? = nil) -> Double? {
        status(m) == .learned ? Baseline.median(pool(m, weekday: weekday)) : nil
    }

    /// Recent values to compare against: the last 21 days, or (after six weeks) the same weekday within the last six weeks.
    private func pool(_ m: Metric, weekday: Int?) -> [Double] {
        if usesWeekdayAdjust, let weekday {
            let same = values(m, in: all.suffix(Baseline.weekdayAdjustAfterDays).filter { Baseline.weekday($0.day) == weekday })
            if same.count >= 3 { return same }
        }
        return values(m, in: window)
    }

    public func band(_ m: Metric, value: Double, weekday: Int?) -> Band {
        guard status(m) == .learned else { return .unknown }
        let pool = pool(m, weekday: weekday)
        let med = Baseline.median(pool)
        let spread = max(Baseline.median(pool.map { abs($0 - med) }), abs(med) * 0.1, 0.0001)
        let off = abs(value - med) / spread
        if off <= 1 { return .usual }
        return off <= 2 ? .aBitOff : .clearlyOff
    }

    static func median(_ xs: [Double]) -> Double {
        let s = xs.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count.isMultiple(of: 2) ? (s[s.count / 2 - 1] + s[s.count / 2]) / 2 : s[s.count / 2]
    }

    /// 1 = Sunday ... 7 = Saturday, from a `yyyy-MM-dd` string (Gregorian, UTC-free).
    static func weekday(_ day: String) -> Int? {
        let p = day.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c.date(from: DateComponents(year: p[0], month: p[1], day: p[2])).map { c.component(.weekday, from: $0) }
    }
}
