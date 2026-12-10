import Darwin
import Foundation
import XCTest
@testable import Headroom

@MainActor
final class MuseRecoveryTests: XCTestCase {
    func testMuseReadingSurvivesTokscaleFailure() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.set("tokscale-mode", "fail")
        try fixture.allowance()
        let store = fixture.store()

        store.refreshUsage()
        try await wait { !store.isRefreshingUsage }
        XCTAssertNotNil(store.usageError)
        XCTAssertEqual(store.limitGroups.first(where: { $0.provider == "Muse" })?.rows.map(\.remaining), [55, 2])
        XCTAssertEqual(fixture.store().limitGroups.first(where: { $0.provider == "Muse" })?.rows.map(\.remaining), [55, 2])
    }

    func testManualRecoveryShowsFreshQuotaAndDoesNotRepeatOnAHealthyRead() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.allowance(expired: true)
        let store = fixture.store()
        store.refreshUsage()
        try await wait { !store.isRefreshingUsage }
        XCTAssertEqual(store.limitGroups.first(where: { $0.provider == "Muse" })?.rows.count, 0)
        try fixture.missing()
        try fixture.set("recovery-mode", "succeed")

        store.refreshUsage(forceMuse: true)
        try await wait { !store.isRefreshingUsage }
        XCTAssertTrue(store.canRecoverMuse)
        XCTAssertTrue(store.museProblem?.fix.contains("Quota out of date") == true)
        XCTAssertEqual(fixture.calls("exec"), 0)

        store.recoverMuseQuota()
        try await wait { !store.isRefreshingUsage }
        XCTAssertEqual(store.limitGroups.first(where: { $0.provider == "Muse" })?.rows.map(\.remaining), [100, 100])
        XCTAssertNil(store.museProblem)
        store.recoverMuseQuota()
        XCTAssertEqual(fixture.calls("exec"), 1)
    }

    func testForcedReadWhileMuseIsBusyRunsAgain() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.missing()
        try fixture.set("muse-hold", "yes")
        let store = fixture.store()
        store.refreshUsage()
        try await wait { fixture.calls("usage") == 1 }
        store.refreshUsage(forceMuse: true)
        try fixture.set("muse-hold", "no")

        try await wait { !store.isRefreshingUsage }
        XCTAssertEqual(fixture.calls("usage"), 2)
        XCTAssertEqual(fixture.calls("exec"), 0)
    }

    func testAutoRecoveryAttemptsOnceForKnownResetAcrossRelaunch() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.allowance(expired: true)
        let store = fixture.store()
        XCTAssertFalse(store.automaticallyRecoverMuse)
        store.automaticallyRecoverMuse = true

        store.refreshUsage()
        try await wait { !store.isRefreshingUsage }
        try fixture.missing()
        store.refreshUsage(forceMuse: true)
        try await wait { !store.isRefreshingUsage }
        XCTAssertEqual(fixture.calls("exec"), 1)

        let relaunched = fixture.store()
        XCTAssertTrue(relaunched.automaticallyRecoverMuse)
        relaunched.refreshUsage(forceMuse: true)
        try await wait { !relaunched.isRefreshingUsage }
        XCTAssertEqual(fixture.calls("exec"), 1)
        XCTAssertTrue(relaunched.canRecoverMuse)
    }

    func testNewMuseActivityRequestsAnotherReadWithoutSpendingAPrompt() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.missing()
        let store = fixture.store()
        store.refreshUsage()
        try await wait { !store.isRefreshingUsage }
        try fixture.allowance()
        let activity = Int(Date().addingTimeInterval(2).timeIntervalSince1970 * 1000)
        try fixture.set("sessions", """
        {"sessions":[{"client":"muse","sessionId":"new","lastActiveMs":\(activity)}],"totalCost":0}
        """)

        store.refreshActivity()
        try await wait { !store.isRefreshingSessions && !store.isRefreshingUsage }
        XCTAssertNil(store.activityError)
        XCTAssertEqual(fixture.calls("usage"), 2)
        XCTAssertEqual(fixture.calls("exec"), 0)
        XCTAssertEqual(store.limitGroups.first(where: { $0.provider == "Muse" })?.rows.map(\.remaining), [55, 2])
    }

    private func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<250 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw NSError(domain: "Muse fixture timed out", code: 1)
    }

    private struct Fixture {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "headroom-muse-test." + UUID().uuidString
        let defaults: UserDefaults
        let originalEnv = ProcessInfo.processInfo.environment

        init() throws {
            defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try set("tokscale-mode", "ok")
            try set("muse-hold", "no")
            try set("recovery-mode", "fail")
            try set("sessions", #"{"sessions":[],"totalCost":0}"#)
            try set("recovered", quota(window: 0, weekly: 0, expired: false))
            try executable("muse", """
            #!/bin/sh
            fixture=$(dirname "$0")
            echo "$1" >> "$fixture/muse-calls"
            if [ "$1" = exec ]; then
              [ "$(cat "$fixture/recovery-mode")" = succeed ] || exit 1
              cp "$fixture/recovered" "$fixture/quota"
            else
              while [ "$(cat "$fixture/muse-hold")" = yes ]; do sleep .02; done
              cat "$fixture/quota"
            fi
            """, override: "HEADROOM_MUSE")
            try executable("opencode", """
            #!/bin/sh
            echo '{}'
            """, override: "HEADROOM_OPENCODE")
            try executable("tokscale", """
            #!/bin/sh
            cd "$(dirname "$0")" || exit 1
            case "$1" in
              sessions) cat sessions ;;
              graph) echo '{"contributions":[]}' ;;
              usage)
                [ "$(cat tokscale-mode)" = fail ] && exit 12
                echo '[]'
                ;;
            esac
            """)
            defaults.set(dir.appendingPathComponent("tokscale").path, forKey: "tokscalePath")
        }

        @MainActor func store() -> UsageStore { UsageStore(support: dir, defaults: defaults) }

        func cleanUp() {
            defaults.removePersistentDomain(forName: suite)
            for key in ["HEADROOM_MUSE", "HEADROOM_OPENCODE"] {
                if let value = originalEnv[key] { setenv(key, value, 1) } else { unsetenv(key) }
            }
            try? FileManager.default.removeItem(at: dir)
        }

        func calls(_ command: String) -> Int {
            let log = try? String(contentsOf: dir.appendingPathComponent("muse-calls"), encoding: .utf8)
            return log?.split(separator: "\n").filter { $0 == command }.count ?? 0
        }

        func missing() throws { try set("quota", #"{"allowance":null,"reason":"server_sent_no_usage"}"#) }

        func allowance(expired: Bool = false) throws { try set("quota", quota(window: 45, weekly: 98, expired: expired)) }

        private func quota(window: Int, weekly: Int, expired: Bool) -> String {
            let reset = Int(Date().addingTimeInterval(expired ? -60 : 3600).timeIntervalSince1970 * 1000)
            return """
            {"allowance":{"window":{"usedPercent":\(window),"resetsAtMs":\(reset)},
                          "weekly":{"usedPercent":\(weekly),"resetsAtMs":\(reset)}}}
            """
        }

        func set(_ name: String, _ value: String) throws {
            try value.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }

        private func executable(_ name: String, _ code: String, override: String? = nil) throws {
            try set(name, code)
            let path = dir.appendingPathComponent(name).path
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
            if let override { setenv(override, path, 1) }
        }
    }
}
