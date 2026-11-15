@testable import UsageTray
import XCTest

/// Stepping through a shelf with ← and → while Quick Look is open.
@MainActor
final class QuickLookNavigationTests: XCTestCase {
    func testArrowsMoveOneItemAtATime() {
        XCTAssertEqual(QuickLookNavigation.index(from: 0, offset: 1, count: 3), 1)
        XCTAssertEqual(QuickLookNavigation.index(from: 2, offset: -1, count: 3), 1)
    }

    func testThePreviewStopsAtBothEnds() {
        XCTAssertEqual(QuickLookNavigation.index(from: 0, offset: -1, count: 3), 0, "the first item has nothing before it")
        XCTAssertEqual(QuickLookNavigation.index(from: 2, offset: 1, count: 3), 2, "nor the last anything after")
    }

    func testAnEmptyShelfHasNowhereToGo() {
        XCTAssertEqual(QuickLookNavigation.index(from: 0, offset: 1, count: 0), 0)
    }
}
