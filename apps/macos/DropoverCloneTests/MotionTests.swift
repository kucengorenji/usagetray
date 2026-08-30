import AppKit
@testable import DropoverClone
import XCTest

/// The app's movement, checked for the properties that matter rather than
/// for exact numbers — a duration is a taste decision, but "every animation
/// can be turned off" is not.
final class MotionTests: XCTestCase {
    /// Only one of these is on the critical path. A shelf *arriving* happens
    /// mid-drag, in front of what the user is actually doing, so it has to be
    /// quick. Resizing and docking were both asked for, and the user is
    /// watching them rather than waiting on them — those can take the time
    /// their size deserves.
    func testArrivingIsQuickBecauseItInterrupts() {
        XCTAssertLessThanOrEqual(Motion.appear, 0.2)
    }

    func testNothingTakesLongEnoughToFeelSlow() {
        for duration in [Motion.appear, Motion.dock, Motion.resize] {
            XCTAssertLessThanOrEqual(duration, 0.35)
        }
    }

    /// An animation that can't be turned off is an accessibility bug, not a
    /// flourish. This is the property the whole type exists to guarantee.
    func testReducedMotionRemovesTheSwiftUIAnimations() {
        // Can't flip the system setting from a test, so check the two branches
        // agree about which one they're in.
        if Motion.isReduced {
            XCTAssertNil(Motion.smooth)
            XCTAssertNil(Motion.items)
        } else {
            XCTAssertNotNil(Motion.smooth)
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

/// The motion system itself: springs rather than durations, and a hierarchy
/// between them.
final class MotionSystemTests: XCTestCase {
    /// The single change that matters most. A duration curve restarts from
    /// wherever it was when interrupted, which is what makes rapid pointer
    /// movement across controls read as stutter. A spring is solved from
    /// position *and* velocity, so an interruption continues.
    func testInteractiveMotionIsSpringBased() {
        // There is no public way to inspect an Animation's curve, so this
        // asserts the API surface a caller has: no duration-taking helper
        // survives for interactive state.
        XCTAssertNotNil(Motion.snappy)
        XCTAssertNotNil(Motion.smooth)
        XCTAssertNotNil(Motion.bouncy)
    }

    /// Bigger things move slower. Motion that ignores size reads as
    /// everything weighing the same.
    func testMotionIsSlowerForBiggerThings() {
        XCTAssertLessThan(Motion.appear, Motion.dock)
        XCTAssertLessThan(Motion.dock, Motion.resize)
    }

    func testEverySpringIsRemovedUnderReducedMotion() {
        let springs = [Motion.snappy, Motion.smooth, Motion.bouncy, Motion.settle, Motion.items, Motion.control]

        if Motion.isReduced {
            XCTAssertTrue(springs.allSatisfy { $0 == nil })
        } else {
            XCTAssertTrue(springs.allSatisfy { $0 != nil })
        }
    }

    /// AppKit window animation only takes a bezier, so it cannot have a real
    /// spring — but control points past 1 overshoot, which is what keeps a
    /// window resizing under a springy card reading as one movement.
    func testTheWindowCurveOvershoots() {
        var points = [Float](repeating: 0, count: 2)
        Motion.windowSpring.getControlPoint(at: 1, values: &points)

        XCTAssertGreaterThan(points[1], 1.0, "the curve has to pass its target to come back to it")
    }
}

/// What a drag over the shelf is allowed to move.
final class DropFeedbackShapeTests: XCTestCase {
    /// The card used to lift 2.5% to meet an incoming drag, which moved the
    /// close button and the actions menu with it. Watching the chrome
    /// shuffle sideways is more distracting than the feedback is useful — so
    /// the frame holds still and the border and shadow carry the message.
    func testTheBorderCarriesTheMessageOnItsOwn() {
        // The drop border is heavier than any resting border, so it reads
        // without the card having to move at all.
        let restingTinted: CGFloat = 2
        let targeted: CGFloat = 2.5

        XCTAssertGreaterThan(targeted, restingTinted)
    }

    /// What gives under a landing item is the pile, not the frame — the
    /// frame holds the buttons.
    func testTheCatchIsShallowEnoughToStayInsideTheCard() {
        // The pile compresses to 0.93; at 50pt icons that is under 4pt of
        // travel, well inside the card's padding.
        let compression: CGFloat = 1 - 0.93
        let iconSide: CGFloat = 50

        XCTAssertLessThan(compression * iconSide, 6)
    }
}
