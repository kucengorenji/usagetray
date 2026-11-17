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

    func testAnEdgePushPeeksAndAClickOpens() {
        XCTAssertEqual(send(.pointerEntered), [.cancelCollapse])
        XCTAssertEqual(state.phase, .closed, "ordinary hover is inert")

        send(.edgePushed)
        XCTAssertEqual(state.phase, .peek)

        XCTAssertEqual(send(.clicked), [.cancelHoverDwell, .haptic])
        XCTAssertEqual(state.phase, .open)
    }

    func testAPressSquashesAndTheReleaseOpens() {
        send(.pointerEntered, .edgePushed)
        XCTAssertEqual(send(.pressed), [])
        XCTAssertTrue(state.isPressed)
        XCTAssertEqual(state.phase, .peek, "held, not yet opened")

        XCTAssertEqual(send(.released(inside: true)), [.cancelHoverDwell, .haptic])
        XCTAssertFalse(state.isPressed)
        XCTAssertEqual(state.phase, .open)
    }

    func testAPressReleasedOffTheNotchDoesNotOpen() {
        send(.pointerEntered, .edgePushed, .pressed)

        XCTAssertEqual(send(.released(inside: false)), [])
        XCTAssertFalse(state.isPressed)
        XCTAssertEqual(state.phase, .peek)
    }

    func testAReleaseWithoutAPressDoesNothing() {
        send(.pointerEntered, .edgePushed)

        XCTAssertEqual(send(.released(inside: true)), [])
        XCTAssertEqual(state.phase, .peek, "the second report of one release must not reopen")
    }

    func testAnOpenNotchIgnoresPresses() {
        send(.clicked, .pressed)

        XCTAssertFalse(state.isPressed)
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
        send(.pointerEntered, .edgePushed, .pointerExited, .collapseGraceElapsed)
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
        send(.pointerEntered, .edgePushed)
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

    func testHoverAndUnarmedClicksNeverOpen() {
        send(.pointerEntered, .hoverDwellElapsed, .pressed, .released(inside: true))
        XCTAssertEqual(state.phase, .closed)
        XCTAssertFalse(state.isPressed)
    }

    func testEdgeTravelRequiresUpwardIntentAndResetsAfterLeaving() {
        let target = NSRect(x: 100, y: 76, width: 200, height: 24)
        let edge = NSPoint(x: 150, y: target.maxY)
        var push = NotchEdgePush()
        XCTAssertFalse(push.update(at: edge, delta: .zero, target: target))
        XCTAssertFalse(push.update(at: edge, delta: NSPoint(x: 20, y: -1), target: target))
        XCTAssertFalse(push.update(at: edge, delta: NSPoint(x: 0, y: -4), target: target))
        XCTAssertTrue(push.update(at: edge, delta: NSPoint(x: 0, y: -6), target: target))
        XCTAssertFalse(push.update(at: edge, delta: NSPoint(x: 0, y: -20), target: target))
        XCTAssertFalse(push.update(at: NSPoint(x: 50, y: 100), delta: .zero, target: target))
        XCTAssertTrue(push.update(at: edge, delta: NSPoint(x: 0, y: -10), target: target))
    }

    func testMovingUpBelowTheEdgeDoesNotArmTheNotch() {
        var push = NotchEdgePush()
        let target = NSRect(x: -300, y: 500, width: 200, height: 24)
        XCTAssertFalse(push.update(at: NSPoint(x: -200, y: 510), delta: NSPoint(x: 0, y: -50), target: target))
        XCTAssertFalse(push.update(at: NSPoint(x: -200, y: 524), delta: NSPoint(x: 0, y: 20), target: target))
        XCTAssertTrue(push.update(at: NSPoint(x: -200, y: 524), delta: NSPoint(x: 0, y: -10), target: target))
    }

    func testASlowApproachArmsOnArrivalWithoutNeedingEventsBeyondTheEdge() {
        var push = NotchEdgePush()
        let target = NSRect(x: 100, y: 76, width: 200, height: 24)
        for y in stride(from: 80, through: 95, by: 5) {
            XCTAssertFalse(push.update(at: NSPoint(x: 150, y: y), delta: NSPoint(x: 0, y: -5), target: target))
        }
        XCTAssertTrue(push.update(at: NSPoint(x: 150, y: 100), delta: NSPoint(x: 0, y: -5), target: target))
    }

    @MainActor
    func testTopmostPixelAcceptsAnArmedClickAndHiddenNotchesIgnoreInput() {
        let screen = NSRect(x: -1000, y: 200, width: 1000, height: 800)
        let placement = NotchPlacement(
            displayID: 0, screenFrame: screen,
            notchRect: NSRect(x: -600, y: 976, width: 200, height: 24), isHardware: false
        )
        let model = NotchModel(
            placement: placement, tray: TrayModel(store: ShelfStore(persistence: nil)),
            media: MediaModel(source: nil, clients: nil), usage: UsageModel(),
            behaviour: NotchBehaviour(hapticsEnabled: false)
        )
        let controller = NotchWindowController(model: model)
        defer { controller.teardown() }
        let edge = NSPoint(x: placement.notchRect.midX, y: screen.maxY)
        XCTAssertTrue(model.contains(edge), "the exact top edge used to be excluded")
        controller.updatePointer(at: edge)
        controller.mouseDown(at: edge, isLeft: true)
        controller.mouseUp(at: edge)
        XCTAssertEqual(model.phase, .closed)
        controller.updatePointer(at: edge, delta: NSPoint(x: 0, y: -12))
        XCTAssertEqual(model.phase, .peek)
        controller.mouseDown(at: edge, isLeft: true)
        XCTAssertTrue(model.state.isPressed)
        controller.mouseUp(at: edge)
        XCTAssertEqual(model.phase, .open)
        controller.setHidden(true)
        controller.updatePointer(at: edge, delta: NSPoint(x: 0, y: -12))
        controller.mouseDown(at: edge, isLeft: true)
        controller.mouseUp(at: edge)
        XCTAssertEqual(model.phase, .closed)
    }

    @MainActor
    func testClosingKeepsDisplayedTabSteadyUntilReopeningOnHome() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let placement = NotchPlacement(
            displayID: 0, screenFrame: screen,
            notchRect: NSRect(x: 620, y: 868, width: 200, height: 32), isHardware: true
        )
        let model = NotchModel(
            placement: placement, tray: TrayModel(store: ShelfStore(persistence: nil)),
            media: MediaModel(source: nil, clients: nil), usage: UsageModel(),
            behaviour: NotchBehaviour(hapticsEnabled: false)
        )
        model.send(.clicked)
        XCTAssertEqual(model.tabSwitchCount, 0, "opening must never trigger a sideways tab-switch spring")
        model.send(.tabSelected(.usage))
        XCTAssertEqual(model.displayedTab, .usage)
        XCTAssertEqual(model.tabSwitchCount, 1)

        model.send(.escapePressed)
        XCTAssertEqual(model.phase, .closed)
        XCTAssertEqual(model.state.tab, .home)
        XCTAssertEqual(model.displayedTab, .usage, "outgoing tab must not jump back to Home during the close fade")
        XCTAssertEqual(model.tabSwitchCount, 1, "closing must not increment tabSwitchCount")

        model.send(.clicked)
        XCTAssertEqual(model.phase, .open)
        XCTAssertEqual(model.displayedTab, .home)
        XCTAssertEqual(model.tabSwitchCount, 1, "reopening on Home must not trigger a sideways tab animation")
    }
}
