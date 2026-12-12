import Foundation
import Testing
@testable import HiveBody

@Suite struct BodyStoreTests {
    let t = Date(timeIntervalSince1970: 1_000)

    func tmp() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("hivebody-\(UUID().uuidString)")
    }
    func day(_ i: Int, steps: Double? = nil, sleep: Double? = nil) -> DaySignals {
        var d = DaySignals(day: String(format: "2026-11-%02d", i))
        if let steps { d.steps = Field(value: steps, confidence: .measured, updated: t) }
        if let sleep { d.sleepHours = Field(value: sleep, confidence: .measured, updated: t) }
        return d
    }

    @Test func saveMergesSameDay() async throws {
        let s = BodyStore(directory: tmp())
        try await s.save(day(5, steps: 3000))
        try await s.save(day(5, sleep: 7))
        let r = try await s.recent(days: 21)
        #expect(r.count == 1)
        #expect(r[0].steps.value == 3000)
        #expect(r[0].sleepHours.value == 7)
    }

    @Test func recentReturnsLast21Sorted() async throws {
        let s = BodyStore(directory: tmp())
        for i in (1...25).shuffled() { try await s.save(day(i, steps: 1)) }
        let r = try await s.recent(days: 21)
        #expect(r.count == 21)
        #expect(r.map(\.day) == r.map(\.day).sorted())
        #expect(r.first?.day == "2026-11-05")
        #expect(r.last?.day == "2026-11-25")
    }

    @Test func eraseAllRemovesEverything() async throws {
        let dir = tmp()
        let s = BodyStore(directory: dir)
        try await s.save(day(5, steps: 3000))
        try await s.saveChoices(BodyChoices(mutedKinds: [.walk], declinedBig: [:], aiConsentedForWhy: true))
        try await s.eraseAll()
        #expect(try await s.recent(days: 21).isEmpty)
        #expect(try await s.loadChoices() == BodyChoices())
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test func declinedBigPersistsAcrossReopen() async throws {
        let dir = tmp()
        let a = BodyStore(directory: dir)
        try await a.saveChoices(BodyChoices(mutedKinds: [], declinedBig: ["2026-12-12": ["moveOrDropTasks"]],
                                            aiConsentedForWhy: false))
        let b = BodyStore(directory: dir)
        #expect(try await b.loadChoices().declinedBig["2026-12-12"] == ["moveOrDropTasks"])
    }
}
