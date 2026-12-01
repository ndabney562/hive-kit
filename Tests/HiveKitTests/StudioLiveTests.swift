#if os(macOS)
import Foundation
import Testing
@testable import HiveKit

/// Opt-in check against the real platforms with the Mac's own Studio Keychain items (HiveMind keychain.py), read-only
/// apart from TikTok/Pinterest writing their rotated refresh token back, exactly as the Mac does. Never runs in CI.
///   STUDIO_LIVE_ACCOUNTS='[{"platform":"youtube","ref":"UC...","brand":"x","handle":"@x"}]' swift test --filter StudioLive
/// Prints counts and post titles only, never a token.
struct MacSecurityVault: StudioVault {
    func get(_ item: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", "hivemind-studio", "-a", item, "-w"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        let v = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return p.terminationStatus == 0 && !v.isEmpty ? v : nil
    }

    func put(_ item: String, _ value: String) throws {
        guard value.range(of: #"^[A-Za-z0-9._~+/=|:!-]{1,4096}$"#, options: .regularExpression) != nil else {
            throw StudioError.badAnswer("token has unexpected characters; not stored")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["-i"]
        let input = Pipe()
        p.standardInput = input
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        try p.run()
        input.fileHandleForWriting.write(Data("add-generic-password -U -s hivemind-studio -a \(item) -w \"\(value)\"\n".utf8))
        try input.fileHandleForWriting.close()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw StudioError.badAnswer("Keychain refused \(item)") }
    }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["STUDIO_LIVE_ACCOUNTS"] != nil))
struct StudioLiveTests {
    @Test func readsEveryAccount() async throws {
        let json = ProcessInfo.processInfo.environment["STUDIO_LIVE_ACCOUNTS"]!
        let accounts = try JSONDecoder().decode([StudioAccount].self, from: Data(json.utf8))
        let tokens = StudioTokens(vault: MacSecurityVault())
        let reader = StudioReader(tokens: tokens)
        var failed = 0
        for a in accounts {
            do {
                let r = try await reader.read(a)
                let top = r.posts.max { ($0.headline ?? 0) < ($1.headline ?? 0) }
                print("LIVE ok \(a.brand) \(a.platform.name): followers \(r.followers.map { String(Int($0)) } ?? "-"), "
                      + "\(r.posts.count) posts, top \"\(top?.title.prefix(40) ?? "")\" \(Int(top?.headline ?? 0)), "
                      + "metrics \(Set(r.posts.flatMap(\.metrics.keys)).sorted()), missing \(r.missing)")
            } catch {
                failed += 1
                print("LIVE FAIL \(a.brand) \(a.platform.name): \(error.localizedDescription)")
            }
        }
        #expect(failed == 0)
    }
}
#endif
