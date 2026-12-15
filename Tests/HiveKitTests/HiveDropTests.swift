import Foundation
import Testing
@testable import HiveKit

private actor FakeDriveClient: DriveClient {
    var uploaded: [(folder: String, name: String, data: Data)] = []
    var files: [String: Data] = [:]

    func seed(path: String, data: Data) {
        files[path] = data
    }

    func list(folder: String) async throws -> [DriveItem] {
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        var folders = Set<String>()
        var items: [DriveItem] = []
        for key in files.keys where key.hasPrefix(prefix) {
            let rest = String(key.dropFirst(prefix.count))
            let parts = rest.split(separator: "/").map(String.init)
            guard let first = parts.first else { continue }
            if parts.count > 1 {
                if folders.insert(first).inserted {
                    items.append(DriveItem(name: first, path: prefix + first, isFolder: true))
                }
            } else {
                items.append(DriveItem(name: first, path: prefix + first, isFolder: false))
            }
        }
        return items.sorted { $0.name < $1.name }
    }

    func upload(name: String, data: Data, folder: String) async throws {
        uploaded.append((folder, name, data))
        files["\(folder)/\(name)"] = data
    }

    func download(path: String) async throws -> Data {
        guard let data = files[path] else { throw HiveDropError.jobNotFound(path) }
        return data
    }

    func uploadNames() -> [String] {
        uploaded.map(\.name)
    }
}

@Suite("HiveDrop")
struct HiveDropTests {
    @Test("submit uploads every input before job.json")
    func submitUploadOrder() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("hivedrop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let f1 = tmp.appendingPathComponent("melody.musicxml")
        let f2 = tmp.appendingPathComponent("notes.txt")
        try Data("<score/>".utf8).write(to: f1)
        try Data("hello".utf8).write(to: f2)

        let fake = FakeDriveClient()
        let drop = HiveDrop(client: fake, sender: "noah", makeID: { "job-001" })
        let id = try await drop.submit(service: "guitar-arranger", files: [f1, f2], options: ["allow_capo": .bool(true)])
        #expect(id == "job-001")

        let names = await fake.uploadNames()
        #expect(names == ["melody.musicxml", "notes.txt", "job.json"])
    }

    @Test("status maps folders to waiting, working, needsReview, done, and failed")
    func statusMapping() async throws {
        let fake = FakeDriveClient()
        let drop = HiveDrop(client: fake)

        await fake.seed(path: "Hive Drop/guitar-arranger/inbox/j-wait/job.json", data: Data("{}".utf8))
        await fake.seed(path: "Hive Drop/guitar-arranger/working/j-work/job.json", data: Data("{}".utf8))

        let reviewRes = try JSONEncoder().encode(HiveDropResult(
            jobID: "j-rev", status: "needs_review", finishedAt: "2026-12-15T12:00:00Z",
            outputs: ["leadsheet.musicxml"], notes: ["photo: check the lead sheet"], error: nil
        ))
        await fake.seed(path: "Hive Drop/guitar-arranger/outbox/j-rev/result.json", data: reviewRes)

        let doneRes = try JSONEncoder().encode(HiveDropResult(
            jobID: "j-done", status: "done", finishedAt: "2026-12-15T12:05:00Z",
            outputs: ["Minuet.musicxml", "Minuet.pdf", "Minuet.mid"], notes: ["Tuning: standard, no capo"], error: nil
        ))
        await fake.seed(path: "Hive Drop/guitar-arranger/outbox/j-done/result.json", data: doneRes)
        await fake.seed(path: "Hive Drop/guitar-arranger/outbox/j-done/Minuet.musicxml", data: Data("<xml/>".utf8))
        await fake.seed(path: "Hive Drop/guitar-arranger/outbox/j-done/Minuet.pdf", data: Data("%PDF".utf8))
        await fake.seed(path: "Hive Drop/guitar-arranger/outbox/j-done/Minuet.mid", data: Data("MThd".utf8))

        let failRes = try JSONEncoder().encode(HiveDropResult(
            jobID: "j-fail", status: "failed", finishedAt: "2026-12-15T12:06:00Z",
            outputs: [], notes: [], error: "could not read the music"
        ))
        await fake.seed(path: "Hive Drop/guitar-arranger/failed/j-fail/result.json", data: failRes)

        #expect(try await drop.status(jobID: "j-wait", service: "guitar-arranger") == .waiting)
        #expect(try await drop.status(jobID: "j-work", service: "guitar-arranger") == .working)
        #expect(try await drop.status(jobID: "j-rev", service: "guitar-arranger") == .needsReview(outputs: ["leadsheet.musicxml"], notes: ["photo: check the lead sheet"]))
        #expect(try await drop.status(jobID: "j-done", service: "guitar-arranger") == .done(outputs: ["Minuet.musicxml", "Minuet.pdf", "Minuet.mid"], notes: ["Tuning: standard, no capo"]))
        #expect(try await drop.status(jobID: "j-fail", service: "guitar-arranger") == .failed(reason: "could not read the music"))

        let dlDir = FileManager.default.temporaryDirectory.appendingPathComponent("hivedrop-dl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dlDir) }
        let downloaded = try await drop.download(jobID: "j-done", service: "guitar-arranger", to: dlDir)
        #expect(downloaded.map(\.lastPathComponent) == ["Minuet.musicxml", "Minuet.pdf", "Minuet.mid"])
    }

    @Test("path escaping Hive Drop root is rejected")
    func rejectsPathTraversal() async throws {
        #expect(throws: HiveDropError.self) {
            _ = try HiveDropPath.safeFolder("../secret")
        }
        #expect(throws: HiveDropError.self) {
            _ = try HiveDropPath.safeComponent("../x")
        }
        let fake = FakeDriveClient()
        let drop = HiveDrop(client: fake)
        await #expect(throws: HiveDropError.self) {
            _ = try await drop.status(jobID: "../escape", service: "guitar-arranger")
        }
    }
}
