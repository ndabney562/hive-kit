import Foundation
import Testing
@testable import HiveKit

struct ProblemReportTests {
    private struct FailingSink: HiveProblemSink {
        struct Boom: Error {}
        func submit(_ report: HiveProblemReport) async throws -> HiveProblemTask {
            throw Boom()
        }
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hive-problem-report-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func validationChecksAppAndTrimmedNote() {
        let blankNote = HiveProblemReport(app: "HiveScore", version: "1.0", note: "   \n  ")
        #expect(!blankNote.isValid)

        let blankApp = HiveProblemReport(app: " ", version: "1.0", note: "Button doesn't respond")
        #expect(!blankApp.isValid)

        let valid = HiveProblemReport(app: "HiveTempo", version: "2.1 (42)", note: "  Crash on Today  ")
        #expect(valid.isValid)
        #expect(valid.trimmedNote == "Crash on Today")
        #expect(valid.displayAppName == "HiveMind AI")
    }

    @Test func asTaskFormatsValidHiveLinkIDAndMetadata() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let date = Date(timeIntervalSince1970: 1_796_515_200) // 2026-12-06 UTC

        let report = HiveProblemReport(
            app: "HiveTempo",
            version: "1.4 (100)",
            note: "Sync spinner never stops\nHappens after switching tabs",
            appState: ["tab": "Today", "planSource": "onDevice"],
            createdAt: date
        )
        let task = report.asTask(screenshotFilename: "shot.png", calendar: cal)

        #expect(HiveLink.isID(task.id))
        #expect(task.id.hasSuffix("-2026-12-06"))
        #expect(task.title == "[Bug: HiveMind AI 1.4 (100)] Sync spinner never stops")
        #expect(task.detail.contains("Happens after switching tabs"))
        #expect(task.detail.contains("State: planSource=onDevice, tab=Today"))
        #expect(task.detail.contains("Screenshot: shot.png"))
        #expect(task.summaryTask.id == task.id)
        #expect(task.summaryTask.title == task.title)
    }

    @Test func reportAndTaskCodableRoundTrip() throws {
        let date = Date(timeIntervalSince1970: 1_796_515_200)
        let report = HiveProblemReport(
            id: UUID(),
            app: "HiveScore",
            version: "1.2",
            note: "Tile clipped",
            screenshotData: Data([0x89, 0x50, 0x4E, 0x47]),
            appState: ["screen": "Score"],
            createdAt: date
        )
        let coding = JSONCoding.readable
        let data = try coding.encoder().encode(report)
        let decoded = try coding.decoder().decode(HiveProblemReport.self, from: data)
        #expect(decoded == report)

        let task = report.asTask(screenshotFilename: "shot.png")
        let taskData = try coding.encoder().encode(task)
        let decodedTask = try coding.decoder().decode(HiveProblemTask.self, from: taskData)
        #expect(decodedTask == task)
    }

    @Test func storePersistsTasksAndOptionalScreenshot() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = HiveProblemReportStore(folder: dir)
        #expect(store.load().isEmpty)

        let t1 = Date(timeIntervalSince1970: 1_796_515_200)
        let t2 = Date(timeIntervalSince1970: 1_796_515_260)
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let first = HiveProblemReport(
            app: "HiveTempo",
            version: "1.0",
            note: "Missing icon",
            screenshotData: png,
            createdAt: t1
        )
        let firstTask = try await store.submit(first)
        #expect(firstTask.screenshotFilename != nil)
        let shotURL = store.screenshotURL(filename: firstTask.screenshotFilename!)
        #expect(try Data(contentsOf: shotURL) == png)

        let second = HiveProblemReport(app: "HiveWorld", version: "1.1", note: "Stale card", createdAt: t2)
        let secondTask = try await store.submit(second)
        #expect(secondTask.screenshotFilename == nil)

        let loaded = store.load()
        #expect(loaded == [firstTask, secondTask])
    }

    @Test func storeRejectsEmptyNoteOrApp() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HiveProblemReportStore(folder: dir)

        await #expect(throws: HiveProblemError.emptyNote) {
            _ = try await store.submit(HiveProblemReport(app: "HiveScore", version: "1.0", note: "   "))
        }
        await #expect(throws: HiveProblemError.emptyApp) {
            _ = try await store.submit(HiveProblemReport(app: " ", version: "1.0", note: "Broken"))
        }
    }

    @Test func failingSinkPropagatesError() async {
        let sink = FailingSink()
        await #expect(throws: FailingSink.Boom.self) {
            _ = try await sink.submit(HiveProblemReport(app: "HiveScore", version: "1.0", note: "Broken"))
        }
    }

    @Test func identicalNotesProduceDistinctTaskIDs() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let date = Date(timeIntervalSince1970: 1_796_515_200)
        let r1 = HiveProblemReport(app: "HiveScore", version: "1.0", note: "Same title", createdAt: date)
        let r2 = HiveProblemReport(app: "HiveScore", version: "1.0", note: "Same title", createdAt: date)
        let t1 = r1.asTask(calendar: cal)
        let t2 = r2.asTask(calendar: cal)
        #expect(t1.id != t2.id)
        #expect(HiveLink.isID(t1.id))
        #expect(HiveLink.isID(t2.id))
    }

    @Test func concurrentSubmissionsAcrossStoreInstancesDoNotLoseReports() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let total = 20
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<total {
                group.addTask {
                    let store = HiveProblemReportStore(folder: dir)
                    _ = try await store.submit(HiveProblemReport(app: "HiveScore", version: "1.0", note: "Issue \(i)"))
                }
            }
            try await group.waitForAll()
        }

        let loaded = HiveProblemReportStore(folder: dir).load()
        #expect(loaded.count == total)
        #expect(Set(loaded.map(\.id)).count == total)
    }
}
