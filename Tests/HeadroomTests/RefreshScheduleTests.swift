import XCTest
@testable import Headroom

final class RefreshScheduleTests: XCTestCase {
    func testDueAtIntervalAndWhenMissing() {
        let now = Date()
        XCTAssertTrue(RefreshSchedule.due(last: nil, now: now, interval: 60))
        XCTAssertFalse(RefreshSchedule.due(last: now.addingTimeInterval(-59), now: now, interval: 60))
        XCTAssertTrue(RefreshSchedule.due(last: now.addingTimeInterval(-60), now: now, interval: 60))
    }

    func testTokscaleGateExcludesWaitingFromTimeout() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("scan")
        let body = """
        #!/bin/sh
        if ! mkdir '\(dir.path)/active' 2>/dev/null; then exit 9; fi
        sleep 1
        rmdir '\(dir.path)/active'
        echo ok
        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let cli = Tokscale(executable: script)
        async let first = cli.runCapturing([], timeout: 1.8)
        async let second = cli.runCapturing([], timeout: 1.8)
        let results = try await [first, second]
        XCTAssertEqual(results.count, 2)
    }
}
