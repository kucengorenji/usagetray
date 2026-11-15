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

@MainActor
final class NotchTabScrollTests: XCTestCase {
    func testAWheelClickIsOneTabEachWay() {
        var scroll = NotchTabScroll()
        XCTAssertEqual(scroll.add(delta: -1, isPrecise: false, now: 10), 1)
        XCTAssertEqual(scroll.add(delta: 1, isPrecise: false, now: 11), -1)
    }

    func testAFastSpinIsNotSeveralTabs() {
        var scroll = NotchTabScroll()
        XCTAssertEqual(scroll.add(delta: -1, isPrecise: false, now: 10), 1)
        XCTAssertNil(scroll.add(delta: -1, isPrecise: false, now: 10.05))
        XCTAssertEqual(scroll.add(delta: -1, isPrecise: false, now: 10.3), 1)
    }

    func testTrackpadScrollingAddsUp() {
        var scroll = NotchTabScroll()
        XCTAssertNil(scroll.add(delta: -15, isPrecise: true, now: 10))
        XCTAssertNil(scroll.add(delta: -15, isPrecise: true, now: 10.01))
        XCTAssertEqual(scroll.add(delta: -15, isPrecise: true, now: 10.02), 1)
        XCTAssertNil(scroll.add(delta: -15, isPrecise: true, now: 10.3))
    }

    func testTurningBackStartsOver() {
        var scroll = NotchTabScroll()
        XCTAssertNil(scroll.add(delta: -30, isPrecise: true, now: 10))
        XCTAssertNil(scroll.add(delta: 30, isPrecise: true, now: 10.01))
        XCTAssertEqual(scroll.add(delta: 15, isPrecise: true, now: 10.02), -1)
    }

    func testALongSwipeCannotOutrunTheSwitch() {
        var scroll = NotchTabScroll()
        XCTAssertEqual(scroll.add(delta: -40, isPrecise: true, now: 10), 1)
        // Enough for another tab, but too soon: spent, not saved up.
        XCTAssertNil(scroll.add(delta: -40, isPrecise: true, now: 10.1))
        XCTAssertNil(scroll.add(delta: -20, isPrecise: true, now: 10.3))
        XCTAssertEqual(scroll.add(delta: -20, isPrecise: true, now: 10.31), 1)
    }
}
