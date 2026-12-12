import Foundation

public enum NudgeKind: String, Codable, Sendable, CaseIterable { case walk, windDown, takeBreak, sleepNote }

public enum Size: Sendable { case small, big }

/// What the app may do about today. Small ones happen automatically (and are told after); big ones wait for a tap.
public enum BodyAction: Equatable, Codable, Sendable {
    case nudge(NudgeKind)
    case lightenFirstTask
    case reorderHardLater
    case moveOrDropTasks
    case restDay
    case foodAdjust(kcal: Int, proteinG: Int)
    case changeBaseTargets

    public var size: Size {
        switch self {
        case .moveOrDropTasks, .restDay, .changeBaseTargets: .big
        default: .small
        }
    }
}

public struct BodyContext: Sendable {
    public var today: DaySignals
    public var baseline: Baseline
    public var nowHour: Int
    /// The last few days, oldest first, ending with today.
    public var recentNights: [DaySignals]
    /// How many times each nudge kind was dismissed today (two mutes it for the day).
    public var dismissals: [NudgeKind: Int]
    public var nudgesSentToday: Int

    public init(today: DaySignals, baseline: Baseline, nowHour: Int, recentNights: [DaySignals],
                dismissals: [NudgeKind: Int], nudgesSentToday: Int) {
        self.today = today; self.baseline = baseline; self.nowHour = nowHour
        self.recentNights = recentNights; self.dismissals = dismissals; self.nudgesSentToday = nudgesSentToday
    }
}

public enum BodyThresholds {
    public static let warmupSleepHours = 5.5
    public static let warmupSteps = 2000.0
    public static let stepsCheckHour = 15
    public static let noBreakMinutes = 180.0
    public static let lateNights = 3
    public static let windDownHour = 22
    public static let maxNudgesPerDay = 4
    public static let workoutFood = BodyAction.foodAdjust(kcal: 150, proteinG: 10)
}

/// Rules for today. Warm-up thresholds apply while a field has under 10 days of history, then the person's own bands.
public func evaluate(_ c: BodyContext) -> [BodyAction] {
    var out: [BodyAction] = []
    var nudges: [NudgeKind] = []
    let b = c.baseline

    if let sleep = c.today.sleepHours.value {
        let wd = Baseline.weekday(c.today.day)
        if let usual = b.usual(.sleepHours, weekday: wd) {
            if sleep < usual {
                switch b.band(.sleepHours, value: sleep, weekday: Baseline.weekday(c.today.day)) {
                case .clearlyOff: out.append(.moveOrDropTasks)
                case .aBitOff: out.append(.reorderHardLater)
                default: break
                }
            }
        } else if sleep < BodyThresholds.warmupSleepHours {
            out.append(.lightenFirstTask)
        }
    }

    if c.nowHour >= BodyThresholds.stepsCheckHour, let steps = c.today.steps.value {
        if let usual = b.usual(.steps, weekday: Baseline.weekday(c.today.day)) {
            if steps < usual, b.band(.steps, value: steps, weekday: Baseline.weekday(c.today.day)) == .clearlyOff {
                nudges.append(.walk)
            }
        } else if steps < BodyThresholds.warmupSteps {
            nudges.append(.walk)
        }
    }

    let lastNights = c.recentNights.suffix(BodyThresholds.lateNights)
    if c.nowHour >= BodyThresholds.windDownHour, lastNights.count == BodyThresholds.lateNights,
       lastNights.allSatisfy({ $0.lateNight.value == true }) {
        nudges.append(.windDown)
    }

    if let stretch = c.today.longestNoBreakMinutes.value, stretch > BodyThresholds.noBreakMinutes {
        nudges.append(.takeBreak)
    }

    if c.today.workout.value == true { out.append(BodyThresholds.workoutFood) }

    let room = max(0, BodyThresholds.maxNudgesPerDay - c.nudgesSentToday)
    let allowed = nudges.filter { (c.dismissals[$0] ?? 0) < 2 }.prefix(room)
    return out + allowed.map { .nudge($0) }
}
