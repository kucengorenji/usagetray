import SwiftUI
@testable import UsageTray
import XCTest

/// The notch's outline: flush and flat on top, squircle corners at the bottom.
final class NotchShapeTests: XCTestCase {
    private let rect = CGRect(x: 0, y: 0, width: 212, height: 32)

    func testTheShapeFillsItsRectExactly() {
        let path = NotchShape(topRadius: 6, bottomRadius: 9).path(in: rect)

        XCTAssertEqual(path.boundingRect.minX, rect.minX, accuracy: 0.01)
        XCTAssertEqual(path.boundingRect.maxX, rect.maxX, accuracy: 0.01)
        XCTAssertEqual(path.boundingRect.minY, rect.minY, accuracy: 0.01)
        XCTAssertEqual(path.boundingRect.maxY, rect.maxY, accuracy: 0.01)
    }

    func testTheTopIsFlatAndTheBottomCornersAreRounded() {
        let path = NotchShape(topRadius: 0, bottomRadius: 9).path(in: rect)

        XCTAssertTrue(path.contains(CGPoint(x: 0.5, y: 0.5)), "flush with the top edge")
        XCTAssertTrue(path.contains(CGPoint(x: rect.maxX - 0.5, y: 0.5)))
        XCTAssertFalse(path.contains(CGPoint(x: 1, y: rect.maxY - 1)))
        XCTAssertFalse(path.contains(CGPoint(x: rect.maxX - 1, y: rect.maxY - 1)))
        XCTAssertTrue(path.contains(CGPoint(x: rect.midX, y: rect.maxY - 0.5)))
    }

    func testTheSquircleSitsInsideACircularCornerOfTheSameRadius() {
        // So drawn over the hardware notch it never shows past its edge.
        let radius: CGFloat = 9
        let path = NotchShape(topRadius: 0, bottomRadius: radius).path(in: rect)
        let centre = CGPoint(x: rect.maxX - radius, y: rect.maxY - radius)
        for step in 1 ..< 20 {
            let angle = CGFloat(step) / 20 * .pi / 2
            let outside = CGPoint(x: centre.x + cos(angle) * (radius + 0.05), y: centre.y + sin(angle) * (radius + 0.05))
            XCTAssertFalse(path.contains(outside), "\(angle)")
        }
    }

    func testTheCornerGivesWayToASmallShape() {
        let corner = ContinuousCorner(radius: 20, smoothing: 0.6, available: 10)

        XCTAssertEqual(corner.radius, 10)
        XCTAssertEqual(corner.extent, 10)

        let path = NotchShape(topRadius: 2, bottomRadius: 40).path(in: CGRect(x: 0, y: 0, width: 30, height: 12))
        XCTAssertFalse(path.boundingRect.isNull)
        XCTAssertFalse(path.boundingRect.width.isNaN)
    }

    func testSmoothingShrinksBeforeTheRadiusDoes() {
        let corner = ContinuousCorner(radius: 10, smoothing: 0.6, available: 13)

        XCTAssertEqual(corner.radius, 10)
        XCTAssertEqual(corner.smoothing, 0.3, accuracy: 0.0001)
    }
}
