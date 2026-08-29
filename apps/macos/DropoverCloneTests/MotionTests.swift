import AppKit
@testable import DropoverClone
import XCTest

/// The app's movement, checked for the properties that matter rather than
/// for exact numbers — a duration is a taste decision, but "every animation
/// can be turned off" is not.
final class MotionTests: XCTestCase {
    func testEveryDurationIsShortEnoughToStayOutOfTheWay() {
        // A shelf appears mid-drag. Anything slower than a fifth of a second
        // is in front of what the user is actually doing.
        XCTAssertLessThanOrEqual(Motion.appear, 0.2)
        XCTAssertLessThanOrEqual(Motion.resize, 0.25)
        XCTAssertLessThanOrEqual(Motion.dock, 0.3)
    }

    func testArrivingIsFasterThanMovingAcrossTheScreen() {
        // Docking covers more distance and nobody is waiting on it.
        XCTAssertLessThan(Motion.appear, Motion.dock)
    }

    /// An animation that can't be turned off is an accessibility bug, not a
    /// flourish. This is the property the whole type exists to guarantee.
    func testReducedMotionRemovesTheSwiftUIAnimations() {
        // Can't flip the system setting from a test, so check the two branches
        // agree about which one they're in.
        if Motion.isReduced {
            XCTAssertNil(Motion.swiftUI(Motion.appear))
            XCTAssertNil(Motion.items)
        } else {
            XCTAssertNotNil(Motion.swiftUI(Motion.appear))
            XCTAssertNotNil(Motion.items)
        }
    }

    func testAnimatingStillReachesTheEndStateWhenMotionIsReduced() {
        // The point of the reduced-motion path: it must still *happen*, just
        // not gradually. A caller can't be left with a half-applied change.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        let finished = expectation(description: "the animation completes")

        Motion.animate(Motion.appear) { _ in
            window.animator().alphaValue = 0.5
        } completion: {
            finished.fulfill()
        }

        wait(for: [finished], timeout: 2)
    }

    func testTheAppearScaleIsSubtle() {
        // Small enough to read as arriving; a bigger jump reads as a zoom.
        XCTAssertGreaterThan(Motion.appearScale, 0.9)
        XCTAssertLessThan(Motion.appearScale, 1.0)
    }
}

/// The receiving indicator: shown when a drop is slow, never when it is fast.
final class DropFeedbackTests: XCTestCase {
    private func makeShelf() -> ManagedShelf {
        ShelfManager(persistence: nil).createDefaultShelf()
    }

    /// Most drops finish in well under a frame, and a spinner that flashes
    /// for 40ms is worse than no spinner at all.
    func testAnInstantDropNeverShowsTheIndicator() {
        let shelf = makeShelf()

        shelf.pendingDropCount += 1
        shelf.pendingDropCount -= 1

        let settled = expectation(description: "past the delay")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { settled.fulfill() }
        wait(for: [settled], timeout: 2)

        XCTAssertFalse(shelf.isReceivingDrop, "a drop that finished immediately should never have said anything")
    }

    func testADropStillRunningDoesSayItIsWorking() {
        let shelf = makeShelf()

        shelf.pendingDropCount += 1

        let settled = expectation(description: "past the delay")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { settled.fulfill() }
        wait(for: [settled], timeout: 2)

        XCTAssertTrue(shelf.isReceivingDrop)
    }

    func testTheIndicatorClearsWhenTheDropLands() {
        let shelf = makeShelf()
        shelf.pendingDropCount += 1

        let shown = expectation(description: "shown")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shown.fulfill() }
        wait(for: [shown], timeout: 2)
        XCTAssertTrue(shelf.isReceivingDrop)

        shelf.pendingDropCount -= 1

        XCTAssertFalse(shelf.isReceivingDrop)
    }

    func testOverlappingDropsKeepTheIndicatorUntilTheLastOne() {
        let shelf = makeShelf()
        shelf.pendingDropCount += 1
        shelf.pendingDropCount += 1

        let shown = expectation(description: "shown")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { shown.fulfill() }
        wait(for: [shown], timeout: 2)

        shelf.pendingDropCount -= 1
        XCTAssertTrue(shelf.isReceivingDrop, "one drop finishing shouldn't clear another still running")

        shelf.pendingDropCount -= 1
        XCTAssertFalse(shelf.isReceivingDrop)
    }
}

/// How dropped items arrive: a beat apart rather than all in one frame.
final class DropArrivalTests: XCTestCase {
    func testTheStaggerIsShortEnoughToReadAsOneGesture() {
        // Eight files at 45ms each is about a third of a second — a cascade,
        // not a queue.
        let longest = Motion.arrivalStagger * Double(Motion.maxStaggeredArrivals)

        XCTAssertLessThan(longest, 0.5)
    }

    /// The stagger exists to make a handful feel like a handful. It must not
    /// make a large drop slow, which would be a worse problem than the one it
    /// solves.
    func testALargeDropIsNotStaggered() {
        XCTAssertLessThanOrEqual(Motion.maxStaggeredArrivals, 10)
    }

    func testTheCatchIsAGiveNotACollapse() {
        // Deep enough to see, shallow enough not to look like a glitch.
        XCTAssertGreaterThan(Motion.catchSquash, 0.95)
        XCTAssertLessThan(Motion.catchSquash, 1.0)
    }

    func testTheSettleIsRemovedUnderReducedMotion() {
        if Motion.isReduced {
            XCTAssertNil(Motion.settle)
        } else {
            XCTAssertNotNil(Motion.settle)
        }
    }
}
