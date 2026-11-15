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
        XCTAssertEqual(scroll.add(dy: -1, isPrecise: false, now: 10), 1)
        XCTAssertEqual(scroll.add(dy: 1, isPrecise: false, now: 11), -1)
    }

    func testAFastSpinIsNotSeveralTabs() {
        var scroll = NotchTabScroll()
        XCTAssertEqual(scroll.add(dy: -1, isPrecise: false, now: 10), 1)
        XCTAssertNil(scroll.add(dy: -1, isPrecise: false, now: 10.05))
        XCTAssertEqual(scroll.add(dy: -1, isPrecise: false, now: 10.3), 1)
    }

    func testTrackpadScrollingAddsUp() {
        var scroll = NotchTabScroll()
        XCTAssertNil(scroll.add(dy: -15, isPrecise: true, now: 10))
        XCTAssertNil(scroll.add(dy: -15, isPrecise: true, now: 10.01))
        XCTAssertEqual(scroll.add(dy: -15, isPrecise: true, now: 10.02), 1)
        XCTAssertNil(scroll.add(dy: -15, isPrecise: true, now: 10.3))
    }

    func testTurningBackStartsOver() {
        var scroll = NotchTabScroll()
        XCTAssertNil(scroll.add(dy: -30, isPrecise: true, now: 10))
        XCTAssertNil(scroll.add(dy: 30, isPrecise: true, now: 10.01))
        XCTAssertEqual(scroll.add(dy: 15, isPrecise: true, now: 10.02), -1)
    }

    func testALongSwipeCannotOutrunTheSwitch() {
        var scroll = NotchTabScroll()
        XCTAssertEqual(scroll.add(dy: -40, isPrecise: true, now: 10), 1)
        // Enough for another tab, but too soon: spent, not saved up.
        XCTAssertNil(scroll.add(dy: -40, isPrecise: true, now: 10.1))
        XCTAssertNil(scroll.add(dy: -20, isPrecise: true, now: 10.3))
        XCTAssertEqual(scroll.add(dy: -20, isPrecise: true, now: 10.31), 1)
    }

    func testAWheelBouncingBackIsNotATab() {
        var scroll = NotchTabScroll()
        XCTAssertEqual(scroll.add(dy: -1, isPrecise: false, now: 10), 1)
        XCTAssertEqual(scroll.add(dy: -1, isPrecise: false, now: 10.25), 1)
        XCTAssertNil(scroll.add(dy: 1, isPrecise: false, now: 10.5), "the wheel settling")
        XCTAssertEqual(scroll.add(dy: 1, isPrecise: false, now: 11), -1)
    }

    func testAGestureKeepsTheDirectionItStepped() {
        var scroll = NotchTabScroll()
        XCTAssertEqual(scroll.add(dy: -40, isPrecise: true, now: 10), 1)
        XCTAssertNil(scroll.add(dy: 40, isPrecise: true, now: 11), "fingers drifting back as they lift")
        scroll.reset()
        XCTAssertEqual(scroll.add(dy: 40, isPrecise: true, now: 11.1), -1)
    }

    func testAGestureKeepsItsAxis() {
        var scroll = NotchTabScroll()
        XCTAssertNil(scroll.add(dx: 0, dy: -20, isPrecise: true, now: 10))
        // Drifting sideways, the other way, doesn't count against it.
        XCTAssertNil(scroll.add(dx: 30, dy: -5, isPrecise: true, now: 10.01))
        XCTAssertEqual(scroll.add(dx: 30, dy: -11, isPrecise: true, now: 10.02), 1)
    }

    func testASidewaysSwipeIgnoresUpAndDown() {
        var swipe = NotchTabScroll(sidewaysOnly: true)
        XCTAssertNil(swipe.add(dx: 2, dy: -40, isPrecise: true, now: 10), "up and down opens and closes the notch")
        XCTAssertNil(swipe.add(dx: -40, dy: 0, isPrecise: true, now: 10.01), "still the same, vertical, gesture")
        swipe.reset()
        XCTAssertEqual(swipe.add(dx: -40, dy: 3, isPrecise: true, now: 10.5), 1, "fingers left: the next tab")
        XCTAssertNil(swipe.add(dy: -1, isPrecise: false, now: 12), "a wheel isn't a swipe")
    }
}
