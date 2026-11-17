@testable import UsageTray
import XCTest

final class NotchVisibilityTests: XCTestCase {
    private typealias Window = NotchVisibility.Window
    private let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let ownPID: pid_t = 42

    func testAFullscreenWindowOfAnotherAppCounts() {
        let video = Window(bounds: display, layer: 0, ownerPID: 7)
        XCTAssertTrue(NotchVisibility.isFullscreen(windows: [video], displayBounds: display, ownPID: ownPID))
    }

    func testAMaximisedWindowLeavesTheMenuBarAndDoesNotCount() {
        let maximised = Window(bounds: CGRect(x: 0, y: 32, width: 1512, height: 950), layer: 0, ownerPID: 7)
        XCTAssertFalse(NotchVisibility.isFullscreen(windows: [maximised], displayBounds: display, ownPID: ownPID))
    }

    func testOurOwnWindowsAndOverlaysDoNotCount() {
        let ours = Window(bounds: display, layer: 0, ownerPID: ownPID)
        let overlay = Window(bounds: display, layer: 25, ownerPID: 7)
        XCTAssertFalse(NotchVisibility.isFullscreen(windows: [ours, overlay], displayBounds: display, ownPID: ownPID))
    }

    func testAFullscreenWindowOnAnotherDisplayDoesNotCount() {
        let elsewhere = Window(bounds: CGRect(x: 1512, y: 0, width: 1920, height: 1080), layer: 0, ownerPID: 7)
        XCTAssertFalse(NotchVisibility.isFullscreen(windows: [elsewhere], displayBounds: display, ownPID: ownPID))
    }

    func testDisplayBoundsFlipToTheWindowServersCoordinates() {
        // An external above-left of a 982pt-tall primary.
        let frame = CGRect(x: -1920, y: 982, width: 1920, height: 1080)
        XCTAssertEqual(
            NotchVisibility.displayBounds(of: frame, primaryHeight: 982),
            CGRect(x: -1920, y: -1080, width: 1920, height: 1080)
        )
    }

    func testTheVisibilityRule() {
        XCTAssertTrue(NotchVisibility.isVisible(hidesInFullscreen: true, isFullscreen: false, isLocked: false))
        XCTAssertFalse(NotchVisibility.isVisible(hidesInFullscreen: true, isFullscreen: true, isLocked: false))
        XCTAssertTrue(NotchVisibility.isVisible(hidesInFullscreen: false, isFullscreen: true, isLocked: false))
        XCTAssertFalse(NotchVisibility.isVisible(hidesInFullscreen: false, isFullscreen: false, isLocked: true))
    }

    func testCustomFullscreenAtFloatingLevelCountsButSystemPanelsDoNot() {
        let video = Window(bounds: display, layer: 3, ownerPID: 7)
        XCTAssertTrue(NotchVisibility.isFullscreen(windows: [video], displayBounds: display, ownPID: ownPID))
        let dock = Window(bounds: display, layer: 20, ownerPID: 8, isApplication: false)
        XCTAssertFalse(NotchVisibility.isFullscreen(windows: [dock], displayBounds: display, ownPID: ownPID))
    }

    func testSameAppWindowResizingChangesFullscreenWithoutAnActivationEvent() {
        let normal = Window(bounds: CGRect(x: 0, y: 150, width: 1920, height: 868), layer: 0, ownerPID: 7)
        let external = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let fullscreen = Window(bounds: external, layer: 0, ownerPID: 7)
        XCTAssertFalse(NotchVisibility.isFullscreen(windows: [normal], displayBounds: external, ownPID: ownPID))
        XCTAssertTrue(NotchVisibility.isFullscreen(windows: [fullscreen], displayBounds: external, ownPID: ownPID))
        let builtIn = CGRect(x: -1512, y: 98, width: 1512, height: 982)
        XCTAssertFalse(NotchVisibility.isFullscreen(windows: [fullscreen], displayBounds: builtIn, ownPID: ownPID))
    }
}
