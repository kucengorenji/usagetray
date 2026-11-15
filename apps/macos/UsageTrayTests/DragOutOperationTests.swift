import AppKit
@testable import UsageTray
import XCTest

/// Copy or move when an item is dragged off the shelf.
///
/// The modifier is read as the drag *starts*, not as it lands: by the drop
/// the key may already be released, and the destination app has no say.
@MainActor
final class DragOutOperationTests: XCTestCase {
    func testItFollowsThePreferenceWithNoModifier() {
        XCTAssertEqual(DragOutOperation.current(default: .copy, modifiers: []), .copy)
        XCTAssertEqual(DragOutOperation.current(default: .move, modifiers: []), .move)
    }

    /// ⌘ asks for the opposite of whatever the preference says, once —
    /// the same shape as ⌥ and ⌘ in Finder.
    func testCommandInvertsThePreferenceForOneDrag() {
        XCTAssertEqual(DragOutOperation.current(default: .copy, modifiers: .command), .move)
        XCTAssertEqual(DragOutOperation.current(default: .move, modifiers: .command), .copy)
    }

    func testOtherModifiersLeaveItAlone() {
        // ⇧ already means "keep the shelf open" during a drag out (Tip #10)
        // and must not also change what the drag does.
        XCTAssertEqual(DragOutOperation.current(default: .copy, modifiers: .shift), .copy)
        XCTAssertEqual(DragOutOperation.current(default: .copy, modifiers: .option), .copy)
        XCTAssertEqual(DragOutOperation.current(default: .copy, modifiers: [.shift, .option]), .copy)
    }

    func testShiftAndCommandTogetherStillInverts() {
        // Keeping the shelf open and moving the item are independent asks.
        XCTAssertEqual(DragOutOperation.current(default: .copy, modifiers: [.shift, .command]), .move)
    }

    func testEachOptionSaysWhatHappensToTheItem() {
        for operation in DragOutOperation.allCases {
            XCTAssertTrue(
                operation.displayName.contains("shelf"),
                "\(operation) should say what happens to the item on the shelf"
            )
        }
    }
}
