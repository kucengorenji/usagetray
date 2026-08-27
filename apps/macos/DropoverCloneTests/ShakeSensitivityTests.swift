import XCTest
@testable import DropoverClone

final class ShakeSensitivityTests: XCTestCase {
    func testMinSensitivityNeedsTheHighestSpeed() {
        XCTAssertEqual(CursorShakeDetector.minSpeed(forSensitivity: 0), 800)
    }

    func testMaxSensitivityNeedsTheLowestSpeed() {
        XCTAssertEqual(CursorShakeDetector.minSpeed(forSensitivity: 1), 200)
    }

    func testMidSensitivityIsBetweenTheExtremes() {
        let mid = CursorShakeDetector.minSpeed(forSensitivity: 0.5)
        XCTAssertEqual(mid, 500)
    }

    func testOutOfRangeSensitivityIsClamped() {
        XCTAssertEqual(CursorShakeDetector.minSpeed(forSensitivity: -1), 800)
        XCTAssertEqual(CursorShakeDetector.minSpeed(forSensitivity: 2), 200)
    }
}
