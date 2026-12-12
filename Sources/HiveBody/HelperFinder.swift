import Foundation

public struct DayOutcome: Codable, Sendable, Equatable {
    public var day: String
    public var focusDone: Int
    public var focusTotal: Int
    public var foodTargetHit: Bool?

    public init(day: String, focusDone: Int, focusTotal: Int, foodTargetHit: Bool?) {
        self.day = day; self.focusDone = focusDone; self.focusTotal = focusTotal; self.foodTargetHit = foodTargetHit
    }
}

/// Something that seems to help this person. Worded as a pattern ("on days after"), never as a reason.
public struct Helper: Codable, Equatable, Sendable {
    public var cause: String       // what the person did, e.g. "slept over 7.0 h"
    public var effect: String      // what usually followed
    public var pairedDays: Int
    /// True when cause and effect fall on the same day; false when the effect is measured the next day.
    public var sameDay: Bool = false
    public var sentence: String { "On days \(sameDay ? "" : "after ")you \(cause), you usually \(effect)." }
}

public enum HelperThresholds {
    public static let minPairs = 14
    public static let minPerGroup = 4
    public static let minGap = 0.15
}

/// Weekly pass: splits days at the person's own median and compares outcomes. Needs 14 paired days and a clear gap.
public func findHelpers(signals: [DaySignals], outcomes: [DayOutcome]) -> [Helper] {
    var found: [Helper] = []
    let outByDay = Dictionary(outcomes.map { ($0.day, $0) }, uniquingKeysWith: { _, b in b })

    // Sleep the night before vs share of focus tasks done the next day.
    var pairs: [(high: Bool, rate: Double)] = []
    let sleeps = signals.compactMap { $0.sleepHours.value }
    if let median = Optional(Baseline.median(sleeps)), !sleeps.isEmpty {
        for s in signals {
            guard let v = s.sleepHours.value, let next = nextDay(s.day), let o = outByDay[next], o.focusTotal > 0
            else { continue }
            pairs.append((v > median, Double(o.focusDone) / Double(o.focusTotal)))
        }
        if let h = compare(pairs, cause: String(format: "slept over %.1f h", median),
                           effect: "finished more focus tasks the next day") { found.append(h) }
    }

    // Steps the same day vs hitting the HiveBite target.
    let steps = signals.compactMap { $0.steps.value }
    if !steps.isEmpty {
        let median = Baseline.median(steps)
        var fp: [(high: Bool, rate: Double)] = []
        for s in signals {
            guard let v = s.steps.value, let o = outByDay[s.day], let hit = o.foodTargetHit else { continue }
            fp.append((v > median, hit ? 1 : 0))
        }
        if let h = compare(fp, cause: String(format: "walked over %.0f steps", median),
                           effect: "hit your HiveBite target", sameDay: true) { found.append(h) }
    }
    return found
}

private func compare(_ pairs: [(high: Bool, rate: Double)], cause: String, effect: String, sameDay: Bool = false) -> Helper? {
    guard pairs.count >= HelperThresholds.minPairs else { return nil }
    let high = pairs.filter(\.high).map(\.rate), low = pairs.filter { !$0.high }.map(\.rate)
    guard high.count >= HelperThresholds.minPerGroup, low.count >= HelperThresholds.minPerGroup else { return nil }
    let gap = high.reduce(0, +) / Double(high.count) - low.reduce(0, +) / Double(low.count)
    return gap >= HelperThresholds.minGap ? Helper(cause: cause, effect: effect, pairedDays: pairs.count, sameDay: sameDay) : nil
}

func nextDay(_ day: String) -> String? {
    let p = day.split(separator: "-").compactMap { Int($0) }
    guard p.count == 3 else { return nil }
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    guard let d = c.date(from: DateComponents(year: p[0], month: p[1], day: p[2])),
          let n = c.date(byAdding: .day, value: 1, to: d) else { return nil }
    let q = c.dateComponents([.year, .month, .day], from: n)
    return String(format: "%04d-%02d-%02d", q.year!, q.month!, q.day!)
}
