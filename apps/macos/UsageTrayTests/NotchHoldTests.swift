@testable import UsageTray
import XCTest

/// Switching tabs keeps the notch open while the pointer is where the notch
/// was, until it reaches the new shape or leaves the old one.
@MainActor
final class NotchHoldTests: XCTestCase {
    private let tall = NSRect(x: 0, y: 0, width: 100, height: 300)
    private let short = NSRect(x: 0, y: 200, width: 100, height: 100)

    func testWithoutASwitchOnlyTheLiveShapeCounts() {
        var hold = NotchHold()
        XCTAssertFalse(hold.update(NSPoint(x: 50, y: 50), live: [short]))
        XCTAssertTrue(hold.update(NSPoint(x: 50, y: 250), live: [short]))
    }

    func testThePointerLeftBehindByAShrinkStaysInside() {
        var hold = NotchHold()
        hold.begin(around: [tall])
        XCTAssertTrue(hold.update(NSPoint(x: 50, y: 50), live: [short]))
        XCTAssertTrue(hold.contains(NSPoint(x: 50, y: 50), live: [short]))
    }

    func testReachingTheNewShapeEndsTheHold() {
        var hold = NotchHold()
        hold.begin(around: [tall])
        XCTAssertTrue(hold.update(NSPoint(x: 50, y: 250), live: [short]))
        XCTAssertFalse(hold.update(NSPoint(x: 50, y: 50), live: [short]))
    }

    func testLeavingTheOldShapeEndsTheHold() {
        var hold = NotchHold()
        hold.begin(around: [tall])
        XCTAssertFalse(hold.update(NSPoint(x: 500, y: 50), live: [short]))
        XCTAssertFalse(hold.update(NSPoint(x: 50, y: 50), live: [short]))
    }
}
