import AppKit
@testable import DropoverClone
import XCTest

/// Parking a shelf against the side of the screen. Pure geometry, so none of
/// this needs a screen or a panel.
final class ShelfDockTests: XCTestCase {
    private let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
    private let panel = NSSize(width: 200, height: 200)

    // MARK: - Where a docked shelf sits

    func testDockingPutsTheShelfFlushAgainstItsEdge() {
        let left = ShelfDock.dockedOrigin(edge: .left, panelSize: panel, currentOrigin: NSPoint(x: 600, y: 400), screenFrame: screen)
        let right = ShelfDock.dockedOrigin(edge: .right, panelSize: panel, currentOrigin: NSPoint(x: 600, y: 400), screenFrame: screen)

        XCTAssertEqual(left.x, screen.minX)
        XCTAssertEqual(right.x, screen.maxX - panel.width)
    }

    /// Docking moves a shelf sideways, not up and down — otherwise it jumps
    /// away from where you put it.
    func testDockingKeepsTheHeightItWasDraggedTo() {
        let origin = ShelfDock.dockedOrigin(edge: .left, panelSize: panel, currentOrigin: NSPoint(x: 600, y: 412), screenFrame: screen)

        XCTAssertEqual(origin.y, 412)
    }

    func testADockedShelfIsPulledBackOnScreenVertically() {
        let tooHigh = ShelfDock.dockedOrigin(edge: .left, panelSize: panel, currentOrigin: NSPoint(x: 0, y: 5000), screenFrame: screen)
        let tooLow = ShelfDock.dockedOrigin(edge: .left, panelSize: panel, currentOrigin: NSPoint(x: 0, y: -5000), screenFrame: screen)

        XCTAssertLessThanOrEqual(tooHigh.y + panel.height, screen.maxY)
        XCTAssertGreaterThanOrEqual(tooLow.y, screen.minY)
    }

    // MARK: - Retracting

    /// A shelf you can't hit is just gone, so a strip always stays showing.
    func testRetractingLeavesAGrabbableStrip() {
        for edge in ShelfDock.Edge.allCases {
            let origin = ShelfDock.retractedOrigin(edge: edge, panelSize: panel, currentOrigin: NSPoint(x: 0, y: 300), screenFrame: screen)
            let frame = NSRect(origin: origin, size: panel)
            let onScreen = frame.intersection(screen)

            XCTAssertEqual(onScreen.width, ShelfDock.visibleWhenRetracted, accuracy: 0.5, "\(edge) left nothing to grab")
        }
    }

    func testRetractingDoesNotMoveTheShelfVertically() {
        let extended = ShelfDock.dockedOrigin(edge: .right, panelSize: panel, currentOrigin: NSPoint(x: 0, y: 350), screenFrame: screen)
        let retracted = ShelfDock.retractedOrigin(edge: .right, panelSize: panel, currentOrigin: NSPoint(x: 0, y: 350), screenFrame: screen)

        XCTAssertEqual(extended.y, retracted.y)
    }

    func testThePointerOnTheStripBringsTheShelfBack() {
        let origin = ShelfDock.retractedOrigin(edge: .left, panelSize: panel, currentOrigin: NSPoint(x: 0, y: 300), screenFrame: screen)
        let strip = NSRect(origin: origin, size: panel)

        XCTAssertTrue(ShelfDock.shouldExtend(pointer: NSPoint(x: 2, y: 400), retractedFrame: strip))
        XCTAssertFalse(ShelfDock.shouldExtend(pointer: NSPoint(x: 700, y: 400), retractedFrame: strip))
    }

    // MARK: - Snapping

    func testAShelfLetGoNearAnEdgeSnapsToIt() {
        let nearLeft = NSRect(x: 12, y: 300, width: 200, height: 200)
        let nearRight = NSRect(x: 1440 - 200 - 12, y: 300, width: 200, height: 200)

        XCTAssertEqual(ShelfDock.snapTarget(panelFrame: nearLeft, screenFrame: screen), .left)
        XCTAssertEqual(ShelfDock.snapTarget(panelFrame: nearRight, screenFrame: screen), .right)
    }

    func testAShelfLeftInTheMiddleStaysWhereItIs() {
        let middle = NSRect(x: 600, y: 300, width: 200, height: 200)

        XCTAssertNil(ShelfDock.snapTarget(panelFrame: middle, screenFrame: screen))
    }

    /// Measured edge-to-edge, so a wide shelf and a narrow one snap from the
    /// same distance rather than the wide one snapping "sooner".
    func testSnapDistanceDoesNotDependOnShelfWidth() {
        let narrow = NSRect(x: 20, y: 300, width: 100, height: 200)
        let wide = NSRect(x: 20, y: 300, width: 500, height: 200)

        XCTAssertEqual(ShelfDock.snapTarget(panelFrame: narrow, screenFrame: screen), .left)
        XCTAssertEqual(ShelfDock.snapTarget(panelFrame: wide, screenFrame: screen), .left)
    }

    /// "Nearest edge" always answers, unlike snapping.
    func testNearestEdgeAlwaysPicksOne() {
        XCTAssertEqual(ShelfDock.nearestEdge(panelFrame: NSRect(x: 500, y: 0, width: 200, height: 200), screenFrame: screen), .left)
        XCTAssertEqual(ShelfDock.nearestEdge(panelFrame: NSRect(x: 900, y: 0, width: 200, height: 200), screenFrame: screen), .right)
    }
}
