@testable import UsageTray
import XCTest

/// Which displays get a notch, and where the virtual one goes on a display
/// without the hardware.
final class NotchPlacementTests: XCTestCase {
    private let menuBarHeight: CGFloat = 37

    /// A 16" MacBook Pro's built-in display, primary.
    private var builtIn: NotchScreen {
        NotchScreen(
            displayID: 1,
            frame: NSRect(x: 0, y: 0, width: 1728, height: 1117),
            visibleFrame: NSRect(x: 0, y: 0, width: 1728, height: 1080),
            safeAreaTop: menuBarHeight,
            leftArea: NSRect(x: 0, y: 1080, width: 764, height: menuBarHeight),
            rightArea: NSRect(x: 964, y: 1080, width: 764, height: menuBarHeight),
            isBuiltIn: true
        )
    }

    /// A 4K external to the right of it, menu bar 25pt tall.
    private var external: NotchScreen {
        NotchScreen(
            displayID: 2,
            frame: NSRect(x: 1728, y: 0, width: 2560, height: 1440),
            visibleFrame: NSRect(x: 1728, y: 0, width: 2560, height: 1415),
            safeAreaTop: 0,
            leftArea: nil,
            rightArea: nil
        )
    }

    func testAHardwareNotchIsUsedAsIs() {
        let placement = NotchGeometry.placement(for: builtIn)

        XCTAssertTrue(placement.isHardware)
        XCTAssertEqual(placement.notchRect, NSRect(x: 764, y: 1080, width: 200, height: menuBarHeight))
    }

    func testAVirtualNotchIsCentredFlushWithTheTopAndAsTallAsTheMenuBar() {
        let placement = NotchGeometry.placement(for: external)

        XCTAssertFalse(placement.isHardware)
        XCTAssertEqual(placement.notchRect.midX, external.frame.midX)
        XCTAssertEqual(placement.notchRect.maxY, external.frame.maxY)
        XCTAssertEqual(placement.notchRect.height, 25)
    }

    func testAVirtualNotchIsShapedLikeTheHardwareNotLikeAPill() {
        let placement = NotchGeometry.placement(for: external)

        // 185 × 32 on a 14" MacBook Pro, scaled to a 25pt menu bar.
        XCTAssertEqual(placement.notchRect.width, 144)
        XCTAssertGreaterThan(placement.notchRect.width / placement.notchRect.height, 5)
    }

    func testAVirtualNotchMatchesTheBuiltInNotchBesideIt() {
        // The 16" notch is 200 × 37: the external's 25pt notch keeps that shape.
        let placements = NotchGeometry.placements(for: [builtIn, external], mode: .allDisplays)
        let virtual = placements.last

        XCTAssertEqual(virtual?.isHardware, false)
        XCTAssertEqual(virtual?.notchRect.width, 136)
    }

    func testTheHardwareAspectComesFromTheFirstNotchedDisplay() {
        XCTAssertEqual(NotchGeometry.hardwareAspect(of: [external, builtIn]), 200 / menuBarHeight)
        XCTAssertNil(NotchGeometry.hardwareAspect(of: [external]))
    }

    func testTheBottomRadiusScalesWithTheHeightLikeTheHardware() {
        XCTAssertEqual(NotchGeometry.bottomRadius(forHeight: 32), 9)
        XCTAssertEqual(NotchGeometry.bottomRadius(forHeight: 25), 7)
        XCTAssertLessThan(NotchGeometry.bottomRadius(forHeight: 30), 15, "a notch, not a pill")
    }

    func testAVirtualNotchFallsBackToAStandardHeightWhenTheMenuBarAutoHides() {
        let rect = NotchGeometry.virtualNotchRect(screenFrame: external.frame, visibleFrame: external.frame)

        XCTAssertEqual(rect.height, NotchGeometry.fallbackMenuBarHeight)
        XCTAssertEqual(rect.maxY, external.frame.maxY)
    }

    func testAutomaticModeUsesTheNotchAloneWhenTheBuiltInDisplayIsMain() {
        let placements = NotchGeometry.placements(for: [builtIn, external], mode: .automatic)

        XCTAssertEqual(placements.map(\.displayID), [1])
    }

    func testAutomaticModeAddsTheMainDisplayWhenItIsAnExternalOne() {
        // Docked, lid open: the external display has the menu bar, and that
        // is where the work is; the built-in notch stays too.
        let placements = NotchGeometry.placements(for: [external, builtIn], mode: .automatic)

        XCTAssertEqual(placements.map(\.displayID), [2, 1])
        XCTAssertEqual(placements.map(\.isHardware), [false, true])
    }

    func testAutomaticModeUsesTheMainDisplayWhenNoneHasANotch() {
        // Lid closed, or a Mac without a notch.
        let other = NotchScreen(
            displayID: 3,
            frame: NSRect(x: -1920, y: 0, width: 1920, height: 1080),
            visibleFrame: NSRect(x: -1920, y: 0, width: 1920, height: 1055),
            safeAreaTop: 0,
            leftArea: nil,
            rightArea: nil
        )
        let placements = NotchGeometry.placements(for: [external, other], mode: .automatic)

        XCTAssertEqual(placements.map(\.displayID), [2], "the first screen is the one with the menu bar")
        XCTAssertEqual(placements.first?.isHardware, false)
    }

    func testAutomaticModeKeepsItsStoredName() {
        // Saved by earlier versions as "notchedDisplays"; the setting carries over.
        XCTAssertEqual(NotchDisplayMode(rawValue: "notchedDisplays"), .automatic)
    }

    func testMainModeUsesOnlyTheDisplayWithTheMenuBar() {
        XCTAssertEqual(NotchGeometry.placements(for: [external, builtIn], mode: .mainDisplay).map(\.displayID), [2])
        XCTAssertEqual(NotchGeometry.placements(for: [builtIn, external], mode: .mainDisplay).map(\.displayID), [1])
    }

    func testAllModeUsesEveryDisplay() {
        let placements = NotchGeometry.placements(for: [builtIn, external], mode: .allDisplays)

        XCTAssertEqual(placements.map(\.displayID), [1, 2])
        XCTAssertEqual(placements.map(\.isHardware), [true, false])
    }

    func testNoScreensMeansNoNotches() {
        for mode in NotchDisplayMode.allCases {
            XCTAssertTrue(NotchGeometry.placements(for: [], mode: mode).isEmpty)
        }
    }

    func testPinnedDisplayRoleDoesNotFollowTheMenuBar() {
        for screens in [[builtIn, external], [external, builtIn]] {
            XCTAssertEqual(NotchGeometry.placements(for: screens, mode: .builtInDisplay).map(\.displayID), [1])
            XCTAssertEqual(NotchGeometry.placements(for: screens, mode: .externalDisplay).map(\.displayID), [2])
        }
    }

    func testAnUnavailablePinnedDisplayDoesNotJumpToAnotherScreen() {
        XCTAssertTrue(NotchGeometry.placements(for: [external], mode: .builtInDisplay).isEmpty)
        XCTAssertTrue(NotchGeometry.placements(for: [builtIn], mode: .externalDisplay).isEmpty)
    }
}
