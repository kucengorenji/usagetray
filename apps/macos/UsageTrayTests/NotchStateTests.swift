@testable import UsageTray
import XCTest

/// Every rule about how the notch opens and closes, without a window.
final class NotchStateTests: XCTestCase {
    private var state = NotchState()
    private var behaviour = NotchBehaviour()

    @discardableResult
    private func send(_ events: NotchEvent...) -> [NotchEffect] {
        events.flatMap { state.handle($0, behaviour: behaviour) }
    }

    // MARK: - Hover and click

    func testHoverPeeksAfterTheDwellAndAClickOpens() {
        XCTAssertEqual(send(.pointerEntered), [.cancelCollapse, .scheduleHoverDwell])
        XCTAssertEqual(state.phase, .closed, "nothing happens until the dwell has passed")

        send(.hoverDwellElapsed)
        XCTAssertEqual(state.phase, .peek)

        XCTAssertEqual(send(.clicked), [.cancelHoverDwell, .haptic])
        XCTAssertEqual(state.phase, .open)
    }

    func testAPressSquashesAndTheReleaseOpens() {
        send(.pointerEntered)
        XCTAssertEqual(send(.pressed), [])
        XCTAssertTrue(state.isPressed)
        XCTAssertEqual(state.phase, .closed, "held, not yet opened")

        XCTAssertEqual(send(.released(inside: true)), [.cancelHoverDwell, .haptic])
        XCTAssertFalse(state.isPressed)
        XCTAssertEqual(state.phase, .open)
    }

    func testAPressReleasedOffTheNotchDoesNotOpen() {
        send(.pointerEntered, .hoverDwellElapsed, .pressed)

        XCTAssertEqual(send(.released(inside: false)), [])
        XCTAssertFalse(state.isPressed)
        XCTAssertEqual(state.phase, .peek)
    }

    func testAReleaseWithoutAPressDoesNothing() {
        send(.pointerEntered, .hoverDwellElapsed)

        XCTAssertEqual(send(.released(inside: true)), [])
        XCTAssertEqual(state.phase, .peek, "the second report of one release must not reopen")
    }

    func testAnOpenNotchIgnoresPresses() {
        send(.clicked, .pressed)

        XCTAssertFalse(state.isPressed)
    }

    func testOpensOnHoverSkipsThePeek() {
        behaviour.opensOnHover = true
        send(.pointerEntered, .hoverDwellElapsed)

        XCTAssertEqual(state.phase, .open)
    }

    func testGrazingTheNotchDoesNothing() {
        send(.pointerEntered, .pointerExited, .hoverDwellElapsed)

        XCTAssertEqual(state.phase, .closed, "a dwell that fires after leaving must not peek")
    }

    func testAClickOpensStraightFromClosed() {
        send(.clicked)
        XCTAssertEqual(state.phase, .open)
    }

    func testAClickInsideAnOpenNotchChangesNothing() {
        send(.clicked)
        XCTAssertEqual(send(.clicked), [])
        XCTAssertEqual(state.phase, .open)
    }

    func testNoHapticWhenSwitchedOff() {
        behaviour.hapticsEnabled = false
        XCTAssertEqual(send(.clicked), [.cancelHoverDwell])
    }

    // MARK: - Closing

    func testLeavingSchedulesACollapseThatComingBackCancels() {
        send(.pointerEntered, .clicked)

        XCTAssertEqual(send(.pointerExited), [.cancelHoverDwell, .scheduleCollapse])
        XCTAssertEqual(send(.pointerEntered), [.cancelCollapse])
        send(.collapseGraceElapsed)

        XCTAssertEqual(state.phase, .open, "the pointer came back before the grace ran out")
    }

    func testTheGracePeriodClosesOnceThePointerHasStayedAway() {
        send(.pointerEntered, .clicked, .pointerExited, .collapseGraceElapsed)
        XCTAssertEqual(state.phase, .closed)
    }

    func testAPeekClosesWhenThePointerLeaves() {
        send(.pointerEntered, .hoverDwellElapsed, .pointerExited, .collapseGraceElapsed)
        XCTAssertEqual(state.phase, .closed)
    }

    func testClickOutsideAndEscapeClose() {
        send(.clicked, .clickedOutside)
        XCTAssertEqual(state.phase, .closed)

        send(.clicked, .escapePressed)
        XCTAssertEqual(state.phase, .closed)
    }

    // MARK: - Drags

    func testADragOpensTheTray() {
        XCTAssertEqual(send(.dragEntered), [.cancelHoverDwell, .cancelCollapse, .haptic])

        XCTAssertEqual(state.phase, .open)
        XCTAssertEqual(state.tab, .tray)
    }

    func testTheNotchStaysOpenWhileADragIsInsideEvenWithThePointerOut() {
        send(.dragEntered, .pointerEntered, .pointerExited)
        XCTAssertEqual(send(.collapseGraceElapsed), [])

        XCTAssertEqual(state.phase, .open)
    }

    func testADragMovingFromTheSensorToThePanelDoesNotClose() {
        // The sensor over the notch reports the exit, the open panel the
        // entry — in that order — so the collapse has to be cancellable.
        send(.dragEntered)
        XCTAssertEqual(send(.dragExited), [.scheduleCollapse])
        XCTAssertEqual(send(.dragEntered), [.cancelHoverDwell, .cancelCollapse])
        send(.collapseGraceElapsed)

        XCTAssertEqual(state.phase, .open)
    }

    func testAnAbandonedDragClosesAfterTheGrace() {
        send(.dragEntered, .dragExited, .collapseGraceElapsed)
        XCTAssertEqual(state.phase, .closed)
    }

    func testADropWithThePointerStillInsideKeepsTheNotchOpen() {
        send(.dragEntered, .pointerEntered)
        XCTAssertEqual(send(.dragEnded), [])
        XCTAssertEqual(state.phase, .open)
    }

    // MARK: - Gestures

    func testSwipesOpenAndClose() {
        send(.swipedDown)
        XCTAssertEqual(state.phase, .open)

        send(.swipedUp)
        XCTAssertEqual(state.phase, .closed)
    }

    func testSwipesDoNothingWhenSwitchedOff() {
        behaviour.gesturesEnabled = false
        send(.swipedDown)
        XCTAssertEqual(state.phase, .closed)

        send(.clicked, .swipedUp)
        XCTAssertEqual(state.phase, .open)
    }

    // MARK: - Activity and tabs

    func testActivityShowsOnlyWhileClosed() {
        send(.activityChanged(true))
        XCTAssertTrue(state.showsActivity)

        send(.clicked)
        XCTAssertFalse(state.showsActivity)

        send(.escapePressed, .activityChanged(false))
        XCTAssertFalse(state.showsActivity)
    }

    func testAQuickPeekNeedsLiveContent() {
        send(.pointerEntered, .hoverDwellElapsed)
        XCTAssertFalse(state.showsQuickPeek, "an empty notch only swells")

        send(.activityChanged(true))
        XCTAssertTrue(state.showsQuickPeek)

        send(.clicked)
        XCTAssertFalse(state.showsQuickPeek, "open is open")
    }

    func testTheNotchAlwaysOpensOnHome() {
        send(.clicked, .tabSelected(.usage), .escapePressed, .clicked)
        XCTAssertEqual(state.tab, .home)

        send(.tabSelected(.tray), .pointerExited, .collapseGraceElapsed, .clicked)
        XCTAssertEqual(state.tab, .home)
    }

    func testALinkStillOpensItsTab() {
        send(.tabSelected(.usage), .clicked)
        XCTAssertEqual(state.tab, .usage)
    }
}
