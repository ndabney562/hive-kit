import Foundation
import Testing
@testable import HiveBody

@Suite struct HelperFinderTests {
    let t = Date(timeIntervalSince1970: 1_000)

    func dayString(_ i: Int) -> String { String(format: "2026-11-%02d", i) }

    /// Signals for days 1...n; outcome for day i+1 follows `rate(sleepHigh)`.
    func build(n: Int, highRate: Double, lowRate: Double) -> ([DaySignals], [DayOutcome]) {
        var sig: [DaySignals] = [], out: [DayOutcome] = []
        for i in 1...n {
            var d = DaySignals(day: dayString(i))
            let high = i.isMultiple(of: 2)
            d.sleepHours = Field(value: high ? 8 : 5, confidence: .measured, updated: t)
            sig.append(d)
            if i > 1 {
                let prevHigh = (i - 1).isMultiple(of: 2)
                let done = Int(((prevHigh ? highRate : lowRate) * 4).rounded())
                out.append(DayOutcome(day: dayString(i), focusDone: done, focusTotal: 4, foodTargetHit: nil))
            }
        }
        return (sig, out)
    }

    @Test func under14PairedDaysReturnsNothing() {
        let (s, o) = build(n: 13, highRate: 1.0, lowRate: 0.25)   // 12 pairs
        #expect(findHelpers(signals: s, outcomes: o).isEmpty)
    }

    @Test func clearDifferenceReturnsHelper() {
        let (s, o) = build(n: 20, highRate: 1.0, lowRate: 0.25)
        let h = findHelpers(signals: s, outcomes: o)
        #expect(h.count == 1)
        #expect(h[0].pairedDays >= 14)
        #expect(h[0].cause.contains("slept"))
    }

    @Test func noisyDifferenceReturnsNothing() {
        let (s, o) = build(n: 20, highRate: 0.5, lowRate: 0.5)
        #expect(findHelpers(signals: s, outcomes: o).isEmpty)
    }

    @Test func wordingNeverSaysCauses() {
        let (s, o) = build(n: 20, highRate: 1.0, lowRate: 0.25)
        let text = findHelpers(signals: s, outcomes: o).map(\.sentence).joined().lowercased()
        #expect(text.hasPrefix("on days after"))
        #expect(!text.contains("cause"))
        #expect(!text.contains("because"))
    }
}

@Suite struct HelperTimingTests {
    let t = Date(timeIntervalSince1970: 1_000)

    @Test func sameDayStepsHelperIsWordedSameDay() {
        var sig: [DaySignals] = [], out: [DayOutcome] = []
        for i in 1...20 {
            var d = DaySignals(day: String(format: "2026-11-%02d", i))
            let walked = i.isMultiple(of: 2)
            d.steps = Field(value: walked ? 9000 : 1500, confidence: .measured, updated: t)
            sig.append(d)
            out.append(DayOutcome(day: d.day, focusDone: 0, focusTotal: 0, foodTargetHit: walked))
        }
        let h = findHelpers(signals: sig, outcomes: out)
        #expect(h.count == 1)
        #expect(h[0].sentence.lowercased().hasPrefix("on days you walked"))
        #expect(!h[0].sentence.lowercased().contains("after"))
    }
}
