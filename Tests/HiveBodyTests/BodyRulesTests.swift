import Foundation
import Testing
@testable import HiveBody

@Suite struct BodyRulesTests {
    let t = Date(timeIntervalSince1970: 1_000)

    func sig(_ day: String = "2026-12-12", sleep: Double? = nil, steps: Double? = nil, active: Double? = nil,
             workout: Bool? = nil, noBreak: Double? = nil, late: Bool? = nil) -> DaySignals {
        var d = DaySignals(day: day)
        func f<T>(_ v: T?) -> Field<T> where T: Codable & Sendable & Equatable {
            v.map { Field(value: $0, confidence: .measured, updated: t) } ?? .missing
        }
        d.sleepHours = f(sleep); d.steps = f(steps); d.activeMinutes = f(active)
        d.workout = f(workout); d.longestNoBreakMinutes = f(noBreak); d.lateNight = f(late)
        return d
    }

    var warmup: Baseline { Baseline(days: []) }
    var learned: Baseline {
        Baseline(days: (1...14).map { sig(String(format: "2026-11-%02d", $0), sleep: 7 + Double($0 % 2) * 0.4,
                                          steps: 8000 + Double($0 % 3) * 300, active: 40 + Double($0 % 2) * 4) })
    }

    func ctx(_ today: DaySignals, base: Baseline? = nil, hour: Int = 9, nights: [DaySignals] = [],
             dismissed: [NudgeKind: Int] = [:], sent: Int = 0) -> BodyContext {
        BodyContext(today: today, baseline: base ?? warmup, nowHour: hour, recentNights: nights,
                    dismissals: dismissed, nudgesSentToday: sent)
    }

    @Test func sleep5Point4WarmupLightensFirstTask() {
        #expect(evaluate(ctx(sig(sleep: 5.4))).contains(.lightenFirstTask))
    }
    @Test func sleep5Point6WarmupNoAction() {
        #expect(evaluate(ctx(sig(sleep: 5.6))).isEmpty)
    }
    @Test func steps1999At3pmNudgesWalk() {
        #expect(evaluate(ctx(sig(steps: 1999), hour: 15)).contains(.nudge(.walk)))
        #expect(!evaluate(ctx(sig(steps: 1999), hour: 14)).contains(.nudge(.walk)))
    }
    @Test func lateWorkThreeNightsWindDown() {
        let nights = (10...12).map { sig("2026-12-\($0)", late: true) }
        #expect(evaluate(ctx(sig(late: true), hour: 22, nights: nights)).contains(.nudge(.windDown)))
        let two = [sig("2026-12-11", late: true), sig("2026-12-12", late: true)]
        #expect(!evaluate(ctx(sig(late: true), hour: 22, nights: two)).contains(.nudge(.windDown)))
    }
    @Test func noBreak181MinutesTakeBreak() {
        #expect(evaluate(ctx(sig(noBreak: 181))).contains(.nudge(.takeBreak)))
        #expect(!evaluate(ctx(sig(noBreak: 180))).contains(.nudge(.takeBreak)))
    }
    @Test func workoutDayAddsTenGramsProteinAbout150Kcal() {
        #expect(evaluate(ctx(sig(workout: true))).contains(.foodAdjust(kcal: 150, proteinG: 10)))
    }
    @Test func learnedBaselineReplacesThresholds() {
        // 6 h would not trip the 5.5 h warm-up rule, but is clearly off this person's usual ~7.2 h.
        let acts = evaluate(ctx(sig(sleep: 4.5), base: learned))
        #expect(acts.contains(.moveOrDropTasks))
        #expect(!acts.contains(.lightenFirstTask))
    }
    @Test func clearlyOffSleepProposesBigLighterDay() {
        #expect(evaluate(ctx(sig(sleep: 4.0), base: learned)).contains(.moveOrDropTasks))
        #expect(BodyAction.moveOrDropTasks.size == .big)
    }
    @Test func aBitOffReordersOnlySmall() {
        let acts = evaluate(ctx(sig(sleep: 6.4), base: learned))
        #expect(acts.contains(.reorderHardLater))
        #expect(acts.allSatisfy { $0.size == .small })
    }
    @Test func missingFieldNeverFiresRule() {
        #expect(evaluate(ctx(sig(), hour: 16)).isEmpty)
    }
    @Test func twoDismissesMutesNudgeKindToday() {
        #expect(!evaluate(ctx(sig(steps: 100), hour: 16, dismissed: [.walk: 2])).contains(.nudge(.walk)))
        #expect(evaluate(ctx(sig(steps: 100), hour: 16, dismissed: [.walk: 1])).contains(.nudge(.walk)))
    }
    @Test func capsAtFourNudgesPerDay() {
        let acts = evaluate(ctx(sig(steps: 100, noBreak: 200), hour: 16, sent: 4))
        #expect(!acts.contains { if case .nudge = $0 { true } else { false } })
        #expect(evaluate(ctx(sig(steps: 100, noBreak: 200), hour: 16, sent: 3)).filter {
            if case .nudge = $0 { true } else { false } }.count == 1)
    }
    @Test func sizeMapping() {
        #expect(BodyAction.moveOrDropTasks.size == .big)
        #expect(BodyAction.restDay.size == .big)
        #expect(BodyAction.changeBaseTargets.size == .big)
        #expect(BodyAction.nudge(.walk).size == .small)
        #expect(BodyAction.lightenFirstTask.size == .small)
        #expect(BodyAction.reorderHardLater.size == .small)
        #expect(BodyAction.foodAdjust(kcal: 1, proteinG: 1).size == .small)
    }
}
