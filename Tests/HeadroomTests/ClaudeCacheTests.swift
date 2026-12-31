import XCTest
@testable import Headroom

final class ClaudeCacheTests: XCTestCase {
    func testDefaultAccountFallback() throws {
        let data = Data(#"{"oauthAccount":{"accountUuid":"a","emailAddress":"a@example.org"},"cachedUsageUtilization":{"accountUuid":"a","fetchedAtMs":100000,"utilization":{"limits":[{"kind":"weekly_all","percent":59,"percent_precise":58.4}]}}}"#.utf8)
        func read(_ data: Data, at time: Double) -> ProviderUsage? {
            ClaudeExtraAccounts.cachedUsage(data, now: Date(timeIntervalSince1970: time))
        }
        let card = try XCTUnwrap(read(data, at: 110))
        XCTAssertEqual(card.email, "a@example.org")
        XCTAssertEqual(card.metrics[0].remainingPercent, 41.6, accuracy: 0.01)
        XCTAssertNil(read(data, at: 1100))
        let switched = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "a\",\"email", with: "b\",\"email")
        XCTAssertNil(read(Data(switched.utf8), at: 110))
    }

    func testSecondAccountSurvivesAnExpiredLogin() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        func signIn(_ path: String, _ email: String) throws {
            let dir = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(#"{"oauthAccount":{"emailAddress":"\#(email)"}}"#.utf8).write(to: dir.appendingPathComponent(".claude.json"))
        }
        let pokebots = "Library/Application Support/Pokebots/provider-accounts/"
        try signIn(".claude_personal", "me@personal.example")
        try signIn(pokebots + "a", "me@personal.example")
        try signIn(pokebots + "b", "me@work.example")
        try signIn(pokebots + "c", "old@gone.example")
        let dirs = ClaudeExtraAccounts.configDirs(home: home.path)
        XCTAssertEqual(dirs.map(\.lastPathComponent), [".claude_personal", "a", "b", "c"])

        let live = ProviderUsage(provider: "Claude", plan: "Pro", account: nil, email: "me@personal.example",
                                 metrics: [.init(label: "Weekly", usedPercent: 64, remainingPercent: 36)], resetCredits: nil)
        // The Pokebots login stands in for the expired one; the default account is not repeated.
        let backedUp = await ClaudeExtraAccounts.cards(dirs: dirs, skipping: "me@work.example") {
            $0.lastPathComponent == "a" ? .card(live) : .signedOut
        }
        XCTAssertEqual(backedUp, [live])

        // No login works: the account stays, with the reason and no numbers.
        let expired = await ClaudeExtraAccounts.cards(dirs: dirs, skipping: "me@work.example") { _ in .signedOut }
        XCTAssertEqual(expired.map(\.email), ["me@personal.example"])
        XCTAssertTrue(expired[0].metrics.isEmpty)
        XCTAssertEqual(expired[0].notice?.hasPrefix("Login expired"), true)

        let offline = await ClaudeExtraAccounts.cards(dirs: dirs, skipping: "me@work.example") { _ in .failed }
        XCTAssertEqual(offline[0].notice, "Could not read usage. Retrying.")
    }

    func testLastReadingIsKeptWithItsTimeAndThenDropped() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = home.appendingPathComponent(".claude_personal")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"oauthAccount":{"emailAddress":"me@personal.example"}}"#.utf8).write(to: dir.appendingPathComponent(".claude.json"))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let live = ProviderUsage(provider: "Claude", plan: "Pro", account: nil, email: "me@personal.example", metrics: [
            .init(label: "Session", usedPercent: 10, remainingPercent: 90, resetsAt: start.addingTimeInterval(1800)),
            .init(label: "Weekly", usedPercent: 64, remainingPercent: 36, resetsAt: start.addingTimeInterval(86400))], resetCredits: nil)
        let memory = ClaudeExtraAccounts.Memory()
        func poll(after seconds: TimeInterval, _ reading: ClaudeExtraAccounts.Reading) async -> ProviderUsage? {
            await ClaudeExtraAccounts.cards(dirs: [dir], skipping: nil, memory: memory,
                                            now: start.addingTimeInterval(seconds)) { _ in reading }.first
        }
        let first = await poll(after: 0, .card(live))
        XCTAssertEqual(first, live)
        let soon = await poll(after: 300, .failed)
        XCTAssertEqual(soon, live)
        let later = await poll(after: 3600, .failed)
        XCTAssertEqual(later?.metrics.map(\.label), ["Weekly"])
        XCTAssertEqual(later?.notice?.hasPrefix("Could not refresh · Last reading"), true)
        let tooOld = await poll(after: 7 * 3600, .failed)
        XCTAssertEqual(tooOld?.metrics.isEmpty, true)
    }

    func testRateLimitWaits() async {
        let memory = ClaudeExtraAccounts.Memory()
        await memory.wait("a", seconds: 600)
        let blocked = await memory.mustWait("a")
        let other = await memory.mustWait("b")
        let after = await memory.mustWait("a", now: Date().addingTimeInterval(601))
        XCTAssertTrue(blocked)
        XCTAssertFalse(other)
        XCTAssertFalse(after)
    }
}
