import XCTest
@testable import Headroom

final class ClaudeCacheTests: XCTestCase {
    func testDefaultAccountFallback() throws {
        let data = Data(#"{"oauthAccount":{"accountUuid":"a","emailAddress":"a@example.org"},"cachedUsageUtilization":{"accountUuid":"a","fetchedAtMs":100000,"utilization":{"limits":[{"kind":"weekly_all","percent":59,"percent_precise":58.4}]}}}"#.utf8)
        func read(_ data: Data, at time: Double) -> ProviderUsage? {
            ClaudeExtraAccounts.cachedDefault(data, now: Date(timeIntervalSince1970: time))
        }
        let card = try XCTUnwrap(read(data, at: 110))
        XCTAssertEqual(card.email, "a@example.org")
        XCTAssertEqual(card.metrics[0].remainingPercent, 41.6, accuracy: 0.01)
        XCTAssertNil(read(data, at: 1100))
        let switched = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "a\",\"email", with: "b\",\"email")
        XCTAssertNil(read(Data(switched.utf8), at: 110))
    }
}
