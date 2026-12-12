import Foundation
import Testing
@testable import HiveBody

@Suite struct DaySignalsTests {
    let t1 = Date(timeIntervalSince1970: 1_000)
    let t2 = Date(timeIntervalSince1970: 2_000)

    @Test func mergeKeepsNewestPerField() {
        var a = DaySignals(day: "2026-12-12")
        a.steps = Field(value: 4000, confidence: .measured, updated: t1)
        var b = DaySignals(day: "2026-12-12")
        b.sleepHours = Field(value: 7.0, confidence: .measured, updated: t2)
        a.merge(b)
        #expect(a.steps.value == 4000)
        #expect(a.sleepHours.value == 7.0)
    }

    @Test func newerValueWinsForSameField() {
        var a = DaySignals(day: "2026-12-12")
        a.steps = Field(value: 1000, confidence: .measured, updated: t1)
        var b = DaySignals(day: "2026-12-12")
        b.steps = Field(value: 3000, confidence: .measured, updated: t2)
        a.merge(b)
        #expect(a.steps.value == 3000)
    }

    @Test func missingNeverOverwritesMeasured() {
        var a = DaySignals(day: "2026-12-12")
        a.steps = Field(value: 4000, confidence: .measured, updated: t1)
        var b = DaySignals(day: "2026-12-12")
        b.steps = Field(value: nil, confidence: .missing, updated: t2)
        a.merge(b)
        #expect(a.steps.value == 4000)
        #expect(a.steps.confidence == .measured)
    }

    @Test func jsonRoundTrips() throws {
        var a = DaySignals(day: "2026-12-12")
        a.workout = Field(value: true, confidence: .measured, updated: t1)
        let data = try JSONEncoder().encode(a)
        let back = try JSONDecoder().decode(DaySignals.self, from: data)
        #expect(back == a)
    }
}
