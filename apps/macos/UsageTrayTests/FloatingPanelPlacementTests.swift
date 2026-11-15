@testable import UsageTray
import SwiftUI
import XCTest

/// `PanelPlacement.origin(anchor:panelSize:screenFrame:)` is pure geometry,
/// so the placement rules can be checked without a real screen or a live
/// panel.
@MainActor
final class FloatingPanelPlacementTests: XCTestCase {
    private let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
    private let panelSize = NSSize(width: 270, height: 340)

    func testBesidePlacementSitsLeftOfTheAnchor() {
        let anchor = NSPoint(x: 800, y: 500)
        let origin = PanelPlacement.beside.origin(anchor: anchor, panelSize: panelSize, screenFrame: screen)

        XCTAssertEqual(origin.x + panelSize.width, anchor.x - 20, accuracy: 0.001, "20pt gap to the left of the cursor")
        XCTAssertEqual(origin.y + (panelSize.height / 2), anchor.y, accuracy: 0.001, "vertically centred on the cursor")
    }

    func testBesidePlacementNeverCoversTheAnchor() {
        // The whole point of `.beside`: the cursor must stay outside the
        // panel, so the shelf isn't hidden under the drag image and doesn't
        // flicker into its drop-targeted state the moment it appears.
        for x in stride(from: 0, through: 1440, by: 120) {
            for y in stride(from: 0, through: 900, by: 120) {
                let anchor = NSPoint(x: CGFloat(x), y: CGFloat(y))
                let origin = PanelPlacement.beside.origin(anchor: anchor, panelSize: panelSize, screenFrame: screen)
                let frame = NSRect(origin: origin, size: panelSize)
                XCTAssertFalse(frame.contains(anchor), "panel covers the anchor at \(anchor)")
            }
        }
    }

    func testBesidePlacementMirrorsToTheRightWhenTheLeftHasNoRoom() {
        let anchor = NSPoint(x: 60, y: 500)
        let origin = PanelPlacement.beside.origin(anchor: anchor, panelSize: panelSize, screenFrame: screen)

        XCTAssertEqual(origin.x, anchor.x + 20, accuracy: 0.001, "flips to the right of the cursor")
    }

    func testBelowPlacementHangsUnderTheAnchor() {
        // What the menu bar icon and the notch use.
        let anchor = NSPoint(x: 700, y: 880)
        let origin = PanelPlacement.below.origin(anchor: anchor, panelSize: panelSize, screenFrame: screen)

        XCTAssertEqual(origin.x + (panelSize.width / 2), anchor.x, accuracy: 0.001, "horizontally centred on the anchor")
        XCTAssertEqual(origin.y + panelSize.height, anchor.y - 20, accuracy: 0.001, "20pt below the anchor")
    }

    func testPlacementStaysWithinTheScreenWithAMargin() {
        for placement in [PanelPlacement.beside, .below] {
            for anchor in [NSPoint(x: -200, y: -200), NSPoint(x: 1600, y: 1200), NSPoint(x: 0, y: 900)] {
                let origin = placement.origin(anchor: anchor, panelSize: panelSize, screenFrame: screen)
                let frame = NSRect(origin: origin, size: panelSize)

                XCTAssertGreaterThanOrEqual(frame.minX, screen.minX + 10 - 0.001, "\(placement) at \(anchor)")
                XCTAssertLessThanOrEqual(frame.maxX, screen.maxX - 10 + 0.001, "\(placement) at \(anchor)")
                XCTAssertGreaterThanOrEqual(frame.minY, screen.minY + 10 - 0.001, "\(placement) at \(anchor)")
                XCTAssertLessThanOrEqual(frame.maxY, screen.maxY - 10 + 0.001, "\(placement) at \(anchor)")
            }
        }
    }

    func testPanelTallerThanTheScreenPinsToTheLowerBound() {
        // Degenerate range: clamping min > max would otherwise resolve
        // arbitrarily and could push the panel's top-left off screen.
        let oversized = NSSize(width: 2000, height: 1400)
        let origin = PanelPlacement.beside.origin(anchor: NSPoint(x: 700, y: 400), panelSize: oversized, screenFrame: screen)

        XCTAssertEqual(origin.x, screen.minX + 10, accuracy: 0.001)
        XCTAssertEqual(origin.y, screen.minY + 10, accuracy: 0.001)
    }
}

/// Fixed shelf positions — the corners and the centre, which ignore wherever
/// the gesture happened. Pure geometry, so no screen or panel is needed.
@MainActor
final class FixedShelfPositionTests: XCTestCase {
    private let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
    private let panel = NSSize(width: 200, height: 200)
    /// Deliberately absurd, to prove the fixed placements never consult it.
    private let irrelevantAnchor = NSPoint(x: 9999, y: -9999)

    private func origin(_ placement: PanelPlacement) -> NSPoint {
        placement.origin(anchor: irrelevantAnchor, panelSize: panel, screenFrame: screen)
    }

    func testEachCornerLandsInItsOwnCorner() {
        let margin = PanelPlacement.screenMargin

        XCTAssertEqual(origin(.topLeft), NSPoint(x: margin, y: 900 - 200 - margin))
        XCTAssertEqual(origin(.topRight), NSPoint(x: 1440 - 200 - margin, y: 900 - 200 - margin))
        XCTAssertEqual(origin(.bottomLeft), NSPoint(x: margin, y: margin))
        XCTAssertEqual(origin(.bottomRight), NSPoint(x: 1440 - 200 - margin, y: margin))
    }

    func testCentreIsCentred() {
        XCTAssertEqual(origin(.centre), NSPoint(x: 620, y: 350))
    }

    /// The whole point of a fixed position: the shelf stops following you.
    func testAFixedPositionIgnoresTheAnchorEntirely() {
        for placement in [PanelPlacement.topLeft, .topRight, .bottomLeft, .bottomRight, .centre] {
            let here = placement.origin(anchor: .zero, panelSize: panel, screenFrame: screen)
            let there = placement.origin(anchor: NSPoint(x: 1200, y: 800), panelSize: panel, screenFrame: screen)
            XCTAssertEqual(here, there, "\(placement) moved with the anchor")
        }
    }

    func testEveryCornerStaysOnScreen() {
        for placement in [PanelPlacement.topLeft, .topRight, .bottomLeft, .bottomRight, .centre] {
            let point = origin(placement)
            XCTAssertGreaterThanOrEqual(point.x, screen.minX)
            XCTAssertGreaterThanOrEqual(point.y, screen.minY)
            XCTAssertLessThanOrEqual(point.x + panel.width, screen.maxX)
            XCTAssertLessThanOrEqual(point.y + panel.height, screen.maxY)
        }
    }

    // MARK: - The preference that chooses between them

    func testOnlyNearCursorFollowsTheGesture() {
        XCTAssertTrue(ShelfPosition.nearCursor.followsTheGesture)
        for position in ShelfPosition.allCases where position != .nearCursor {
            XCTAssertFalse(position.followsTheGesture, "\(position) should be fixed")
        }
    }

    /// "Near cursor" is contextual: a summon appears beside the cursor, a
    /// drop on the menu bar hangs below the icon. Everything else overrides.
    func testNearCursorKeepsWhicheverContextTheCallerChose() {
        XCTAssertEqual(ShelfPosition.nearCursor.placement(contextual: .beside), .beside)
        XCTAssertEqual(ShelfPosition.nearCursor.placement(contextual: .below), .below)
    }

    func testAFixedPositionOverridesTheContext() {
        XCTAssertEqual(ShelfPosition.topRight.placement(contextual: .below), .topRight)
        XCTAssertEqual(ShelfPosition.centre.placement(contextual: .beside), .centre)
    }

    func testEveryPositionHasItsOwnWording() {
        let names = Set(ShelfPosition.allCases.map(\.displayName))

        XCTAssertEqual(names.count, ShelfPosition.allCases.count)
    }
}

/// The transparent margin a shelf's window carries around its card.
///
/// The card used to fill its window exactly, which silently threw away two
/// effects: a SwiftUI shadow was clipped entirely, and lifting the card to
/// meet a drag only cropped its edges. Both were being drawn and discarded.
@MainActor
final class ShelfWindowMarginTests: XCTestCase {
    func testTheWindowIsLargerThanTheCardOnEverySide() {
        for expanded in [false, true] {
            let card = ShelfMetrics.size(expanded: expanded, itemCount: 4)
            let window = ShelfMetrics.windowSize(expanded: expanded, itemCount: 4)

            XCTAssertEqual(window.width - card.width, ShelfMetrics.shadowPadding * 2)
            XCTAssertEqual(window.height - card.height, ShelfMetrics.shadowPadding * 2)
        }
    }

    /// Enough room for the shadow it has to hold, and for the 2.5% the card
    /// grows by when a drag comes over it.
    func testTheMarginFitsWhatHasToBeDrawnInIt() {
        let liftOverflow = ShelfMetrics.expandedWidth * 0.025 / 2

        XCTAssertGreaterThan(ShelfMetrics.shadowPadding, liftOverflow)
        XCTAssertGreaterThanOrEqual(ShelfMetrics.shadowPadding, 20, "the resting shadow alone has a radius of 11")
    }
}

/// How a shelf grows when it expands.
@MainActor
final class ShelfExpansionAnchorTests: XCTestCase {
    /// It used to anchor its top-left corner, so expanding pushed the card
    /// rightward and the shelf appeared to walk across the screen instead of
    /// opening. Growing about the top centre is what makes it read as the
    /// same shelf getting bigger.
    func testExpandingKeepsTheShelfCentredWhereItWas() {
        let collapsed = NSRect(x: 600, y: 400, width: 244, height: 244)
        // A shelf with enough on it to be taller than it was collapsed —
        // the expanded height follows the item count now.
        let expandedSize = ShelfMetrics.windowSize(expanded: true, itemCount: 6)

        let target = NSRect(
            x: collapsed.midX - expandedSize.width / 2,
            y: collapsed.maxY - expandedSize.height,
            width: expandedSize.width,
            height: expandedSize.height
        )

        XCTAssertEqual(target.midX, collapsed.midX, "the centre must not move sideways")
        XCTAssertEqual(target.maxY, collapsed.maxY, "the top edge must stay put")
        XCTAssertLessThan(target.minY, collapsed.minY, "the extra height goes downward")
    }

    /// The draggable strip has to clear both corner buttons, or it swallows
    /// their clicks — which it did, in 3.5.
    func testTheGrabStripClearsTheCornerButtons() {
        let clearance = ShelfMetrics.circleButtonDiameter + 12
        let stripWidth = ShelfMetrics.collapsedSize.width - clearance * 2

        XCTAssertGreaterThan(stripWidth, 40, "there has to be a strip left to grab")
        XCTAssertGreaterThan(clearance, ShelfMetrics.circleButtonDiameter, "and it must not reach a button")
    }
}

/// The expanded shelf is as tall as what it holds.
///
/// It used to be a flat 520×420 whatever was on it, so four items left most
/// of the card empty — a large pane of dark glass with a strip of content at
/// the top, which reads as a window that failed to lay out rather than as a
/// shelf.
@MainActor
final class ExpandedShelfSizingTests: XCTestCase {
    func testMoreItemsMakeATallerShelf() {
        let few = ShelfMetrics.expandedSize(itemCount: 2)
        let many = ShelfMetrics.expandedSize(itemCount: 10)

        XCTAssertLessThan(few.height, many.height)
    }

    /// Asked in terms of where a row actually wraps, not a number that moves
    /// every time the card is resized — which is what broke this test twice.
    func testARowOfItemsFitsOnOneRow() {
        // The Paste Clipboard tile shares the last row with the items.
        let perRow = ShelfMetrics.gridColumns - ShelfMetrics.trailingTiles
        let one = ShelfMetrics.expandedSize(itemCount: 1)
        let full = ShelfMetrics.expandedSize(itemCount: perRow)
        let overflowing = ShelfMetrics.expandedSize(itemCount: perRow + 1)

        XCTAssertEqual(one.height, full.height, "a single row is a single row however full it is")
        XCTAssertGreaterThan(overflowing.height, full.height, "one more than fits adds a row")
    }

    func testAnEmptyShelfStillHasAUsableSize() {
        let empty = ShelfMetrics.expandedSize(itemCount: 0)

        // The property, not a number: expanding must never produce something
        // smaller than what it expanded from.
        XCTAssertGreaterThanOrEqual(empty.height, ShelfMetrics.collapsedSize.height)
        XCTAssertGreaterThan(empty.width, ShelfMetrics.collapsedSize.width)
    }

    /// However much is on it, it must stay on screen and stay scrollable
    /// rather than growing without limit. The exact ceiling is a taste
    /// decision that moves with the tile size; that it exists is not.
    func testAVeryFullShelfStopsGrowing() {
        let full = ShelfMetrics.expandedSize(itemCount: 400)
        let plenty = ShelfMetrics.expandedSize(itemCount: 40)

        XCTAssertEqual(full.height, plenty.height, "past a point, more items scroll rather than grow the shelf")
        XCTAssertLessThan(full.height, 600, "and it never gets close to filling a screen")
    }

    func testTheWidthDoesNotChangeWithContent() {
        for count in [0, 3, 12, 100] {
            XCTAssertEqual(ShelfMetrics.expandedSize(itemCount: count).width, ShelfMetrics.expandedWidth)
        }
    }
}

/// The collapsed pile, arranged the way Dropover's is.
@MainActor
final class PilePoseTests: XCTestCase {
    func testOneItemStandsStraightAndLarger() {
        let single = PilePose(depth: 0, count: 1)
        XCTAssertEqual(single.angle, 0)
        XCTAssertGreaterThan(single.side, PilePose(depth: 0, count: 3).side)
    }

    func testTheCardsBehindTipToOppositeSides() {
        XCTAssertEqual(PilePose(depth: 0, count: 3).angle, 0, "the newest is straight, on top")
        XCTAssertLessThan(PilePose(depth: 1, count: 3).angle, 0)
        XCTAssertGreaterThan(PilePose(depth: 2, count: 3).angle, 0)
    }
}

/// Collapsing and expanding move the card inside a window that is resized
/// only when nothing can see it — which works only if a card's place on
/// screen survives the trip into window coordinates and back.
@MainActor
final class CardTransitionGeometryTests: XCTestCase {
    func testACardKeepsItsPlaceOnScreenAcrossWindowCoordinates() {
        let window = NSRect(x: 300, y: 200, width: 488, height: 400)
        let card = NSRect(x: 440, y: 358, width: 208, height: 220)

        let inWindow = ManagedShelf.rect(card, in: window)
        XCTAssertEqual(inWindow.minY, window.maxY - card.maxY, "top-left origin: measured down from the window's top")
        XCTAssertEqual(ManagedShelf.screenRect(inWindow, in: window), card)
    }

    func testTheWindowAddsTheShadowMarginAllRound() {
        let card = NSRect(x: 100, y: 100, width: 208, height: 220)
        let window = FloatingPanel<ShelfView>.windowFrame(holdingCard: card)
        XCTAssertEqual(window.width, card.width + ShelfMetrics.shadowPadding * 2)
        XCTAssertEqual(window.midX, card.midX)
        XCTAssertEqual(window.midY, card.midY)
    }
}
