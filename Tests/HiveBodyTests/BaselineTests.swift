import Foundation
import Testing
@testable import HiveBody

@Suite struct BaselineTests {
    let t = Date(timeIntervalSince1970: 1_000)

    func day(_ i: Int, sleep: Double?) -> DaySignals {
        var d = DaySignals(day: String(format: "2026-11-%02d", i))
        if let sleep { d.sleepHours = Field(value: sleep, confidence: .measured, updated: t) }
        return d
    }

    @Test func warmingUpUnderTenDays() {
        let b = Baseline(days: (1...9).map { day($0, sleep: 7) })
        #expect(b.status(.sleepHours) == .warmingUp(daysHave: 9))
        #expect(b.band(.sleepHours, value: 3, weekday: nil) == .unknown)
    }

    @Test func learnedAtTenDaysUsesMedianAndSpread() {
        let b = Baseline(days: (1...10).map { day($0, sleep: $0.isMultiple(of: 2) ? 7.0 : 7.4) })
        #expect(b.status(.sleepHours) == .learned)
        #expect(b.band(.sleepHours, value: 7.2, weekday: nil) == .usual)
        #expect(b.band(.sleepHours, value: 4.0, weekday: nil) == .clearlyOff)
    }

    @Test func aBitOffBetweenOneAndTwoSpreads() {
        let vals: [Double] = [6, 7, 8, 6, 7, 8, 6, 7, 8, 7]   // median 7, spread 1
        let b = Baseline(days: vals.enumerated().map { day($0.offset + 1, sleep: $0.element) })
        #expect(b.band(.sleepHours, value: 5.5, weekday: nil) == .aBitOff)
        #expect(b.band(.sleepHours, value: 4.0, weekday: nil) == .clearlyOff)
    }

    @Test func usesOnlyLast21Days() {
        var days = (1...10).map { day($0, sleep: 3) }   // old, very low
        days += (11...31).map { day($0, sleep: 8) }      // last 21 days
        let b = Baseline(days: days)
        #expect(b.band(.sleepHours, value: 8, weekday: nil) == .usual)
    }

    @Test func missingDaysIgnoredNotZero() {
        let days = (1...12).map { day($0, sleep: $0 <= 4 ? nil : 7.0) }   // 8 real days only
        let b = Baseline(days: days)
        #expect(b.status(.sleepHours) == .warmingUp(daysHave: 8))
    }

    @Test func weekdayAdjustOnlyAfterSixWeeks() {
        let b = Baseline(days: (1...20).map { day($0, sleep: 7) })
        #expect(b.usesWeekdayAdjust == false)
    }
}

@Suite struct BaselineWeekdayTests {
    let t = Date(timeIntervalSince1970: 1_000)

    /// 56 days from 2026-10-01 (a Thursday); Mondays sleep 6 h, other days 9 h.
    func weeks(mondayHours: Double = 6, otherHours: Double = 9, count: Int = 56) -> [DaySignals] {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        let start = c.date(from: DateComponents(year: 2026, month: 10, day: 1))!
        return (0..<count).map { i in
            let d = c.date(byAdding: .day, value: i, to: start)!
            let q = c.dateComponents([.year, .month, .day], from: d)
            var s = DaySignals(day: String(format: "%04d-%02d-%02d", q.year!, q.month!, q.day!))
            let monday = c.component(.weekday, from: d) == 2
            s.sleepHours = Field(value: monday ? mondayHours : otherHours, confidence: .measured, updated: t)
            return s
        }
    }

    @Test func usualMatchesTheWeekdayPoolBandUses() {
        let b = Baseline(days: weeks())
        #expect(b.usesWeekdayAdjust)
        #expect(b.usual(.sleepHours, weekday: 2) == 6)      // Monday
        #expect(b.usual(.sleepHours, weekday: 3) == 9)      // Tuesday
        // 8 h on a Monday is above this person's Monday usual, so it must not read as "below usual".
        #expect(b.usual(.sleepHours, weekday: 2)! < 8)
    }

    @Test func weekdayPoolIgnoresOlderThanSixWeeks() {
        var days = weeks(mondayHours: 6, count: 56)          // old history: Mondays 6 h
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        let start = c.date(from: DateComponents(year: 2026, month: 11, day: 26))!
        for i in 0..<42 {                                     // newest six weeks: Mondays 8 h
            let d = c.date(byAdding: .day, value: i, to: start)!
            let q = c.dateComponents([.year, .month, .day], from: d)
            var s = DaySignals(day: String(format: "%04d-%02d-%02d", q.year!, q.month!, q.day!))
            let monday = c.component(.weekday, from: d) == 2
            s.sleepHours = Field(value: monday ? 8 : 9, confidence: .measured, updated: t)
            days.append(s)
        }
        let b = Baseline(days: days)
        #expect(b.usual(.sleepHours, weekday: 2) == 8)
    }
}
