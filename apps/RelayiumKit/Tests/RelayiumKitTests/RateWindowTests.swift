import XCTest
@testable import RelayiumAppKit

final class RateWindowTests: XCTestCase {
    func testStallsRollbackAndWindow() {
        var stats = RateWindow(now: 0, bytes: 100)
        stats.tick(now: 1, bytes: 150)
        stats.tick(now: 2, bytes: 120)
        stats.tick(now: 3, bytes: 160)
        XCTAssertEqual(stats.samples, [50, 0, 10])
        XCTAssertEqual(stats.average, 20)
        for i in 4...70 { stats.tick(now: Double(i), bytes: 160) }
        XCTAssertEqual(stats.samples.count, 60)
        XCTAssertEqual(stats.peak, 50)
    }
}
