@testable import UsageTray
import XCTest

/// The notch's rect is derived from what macOS reports about the menu bar,
/// so `NotchGeometry` keeps that as pure arithmetic — otherwise none of it
/// could be checked without a notched display physically attached.
@MainActor
final class NotchGeometryTests: XCTestCase {
    /// A 16" MacBook Pro's built-in display, roughly.
    private let screen = NSRect(x: 0, y: 0, width: 1728, height: 1117)
    private let menuBarHeight: CGFloat = 37

    func testScreenWithoutANotchHasNoRect() {
        let rect = NotchGeometry.notchRect(
            screenFrame: screen,
            safeAreaTop: 0,
            leftArea: NSRect(x: 0, y: 1080, width: 700, height: 37),
            rightArea: NSRect(x: 1028, y: 1080, width: 700, height: 37)
        )
        XCTAssertNil(rect, "an external display reports no top safe-area inset")
    }

    func testNotchSitsInTheGapBetweenTheTwoMenuBarAreas() {
        let rect = NotchGeometry.notchRect(
            screenFrame: screen,
            safeAreaTop: menuBarHeight,
            leftArea: NSRect(x: 0, y: 1080, width: 764, height: menuBarHeight),
            rightArea: NSRect(x: 964, y: 1080, width: 764, height: menuBarHeight)
        )

        XCTAssertEqual(rect, NSRect(x: 764, y: 1080, width: 200, height: menuBarHeight))
    }

    func testNotchIsFlushWithTheTopOfTheScreen() {
        let rect = NotchGeometry.notchRect(
            screenFrame: screen,
            safeAreaTop: menuBarHeight,
            leftArea: NSRect(x: 0, y: 1080, width: 764, height: menuBarHeight),
            rightArea: NSRect(x: 964, y: 1080, width: 764, height: menuBarHeight)
        )

        XCTAssertEqual(rect?.maxY, screen.maxY, "the notch reaches the physical top edge")
    }

    func testFallsBackToACentredRectWhenTheAuxiliaryAreasAreMissing() {
        // macOS reports a safe-area inset (so there *is* a notch) but not the
        // areas either side of it.
        let rect = NotchGeometry.notchRect(screenFrame: screen, safeAreaTop: menuBarHeight, leftArea: nil, rightArea: nil)

        XCTAssertEqual(rect?.midX, screen.midX)
        XCTAssertEqual(rect?.width, NotchGeometry.fallbackNotchWidth)
        XCTAssertEqual(rect?.height, menuBarHeight)
    }

    func testFallsBackWhenTheReportedAreasOverlap() {
        // Nonsensical input would otherwise produce a zero or negative width
        // window, which is a target nothing could ever be dropped on.
        let rect = NotchGeometry.notchRect(
            screenFrame: screen,
            safeAreaTop: menuBarHeight,
            leftArea: NSRect(x: 0, y: 1080, width: 900, height: menuBarHeight),
            rightArea: NSRect(x: 800, y: 1080, width: 900, height: menuBarHeight)
        )

        XCTAssertEqual(rect?.width, NotchGeometry.fallbackNotchWidth)
    }

    func testWingsStopShortOfTheFirstMenuBarIcon() {
        let wing = { (icons: [CGFloat]) in
            NotchGeometry.activityWing(notchMaxX: 1000, iconMinXs: icons, flare: 10, minimum: 22, maximum: 34)
        }
        XCTAssertEqual(wing([]), 34, "no icons: full width")
        XCTAssertEqual(wing([1100, 1200]), 34, "icons far off: full width")
        XCTAssertEqual(wing([1200, 1040]), 26, "the nearest icon, less the flare and a gap")
        XCTAssertEqual(wing([1036]), 22, "as narrow as still holds a cover")
        XCTAssertNil(wing([1017]), "no room for a wing on the right at all")
        XCTAssertEqual(wing([990, 1100]), 34, "an icon under the notch is hidden anyway")
    }
}
