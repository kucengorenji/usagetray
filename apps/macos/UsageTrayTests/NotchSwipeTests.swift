@testable import UsageTray
import XCTest

final class NotchSwipeTests: XCTestCase {
    private var tracker = NotchSwipeTracker()

    func testASwipeFiresOnceItPassesTheThreshold() {
        tracker.begin()
        XCTAssertNil(tracker.add(fingerDownDelta: 10))
        XCTAssertNil(tracker.add(fingerDownDelta: 10))
        XCTAssertEqual(tracker.add(fingerDownDelta: 10), .down)
    }

    func testAGestureFiresOnlyOnce() {
        tracker.begin()
        XCTAssertEqual(tracker.add(fingerDownDelta: -40), .up)
        XCTAssertNil(tracker.add(fingerDownDelta: -40), "the rest of the same gesture is ignored")

        tracker.begin()
        XCTAssertEqual(tracker.add(fingerDownDelta: 40), .down, "a new gesture can fire again")
    }

    func testAWobbleThatEndsNearWhereItStartedIsNotASwipe() {
        tracker.begin()
        XCTAssertNil(tracker.add(fingerDownDelta: 20))
        XCTAssertNil(tracker.add(fingerDownDelta: -20))
        XCTAssertNil(tracker.add(fingerDownDelta: 20))
    }

    func testTheFingersDirectionIsTheSameWithAndWithoutNaturalScrolling() {
        // Fingers moving down: natural scrolling reports the content moving
        // down too (positive), classic scrolling the opposite.
        XCTAssertEqual(NotchSwipeTracker.fingerDownDelta(scrollingDeltaY: 5, isDirectionInverted: true), 5)
        XCTAssertEqual(NotchSwipeTracker.fingerDownDelta(scrollingDeltaY: -5, isDirectionInverted: false), 5)
    }
}
