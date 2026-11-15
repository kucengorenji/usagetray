import AppKit
@testable import UsageTray
import SwiftUI
import XCTest

/// Moving items out of a shelf by dragging them.
///
/// The move used to happen on any mouse up, so an item dragged out and
/// dropped nowhere — or cancelled with Esc — left the shelf anyway, and its
/// staged file was deleted with it.
@MainActor
final class DragOutMoveTests: XCTestCase {
    private func shelfWithItemMarkedForMove() -> (ManagedShelf, ShelfItem) {
        let shelf = ManagedShelf(name: "Shelf", store: ShelfStore(persistence: nil))
        let item = ShelfItem(text: "moving")
        shelf.store.add(item)
        shelf.itemsToRemoveAfterDragOut = [item.id]
        return (shelf, item)
    }

    func testACancelledDragKeepsTheItem() {
        let (shelf, item) = shelfWithItemMarkedForMove()

        shelf.finishDragOut(operation: [])

        XCTAssertEqual(shelf.store.items.map(\.id), [item.id])
        XCTAssertTrue(shelf.itemsToRemoveAfterDragOut.isEmpty, "a cancelled drag must not leave a removal pending for the next one")
    }

    func testAnAcceptedDropMovesTheItem() {
        let (shelf, _) = shelfWithItemMarkedForMove()

        shelf.finishDragOut(operation: .copy)

        XCTAssertTrue(shelf.store.items.isEmpty)
        XCTAssertTrue(shelf.itemsToRemoveAfterDragOut.isEmpty)
    }

    /// The whole fix rests on this: if the method can't be installed, every
    /// move falls back to guessing from mouse up.
    func testTheShelfsHostingViewCanReportHowADragEnded() {
        let view = DragReportingHostingView(rootView: Text("shelf"))

        XCTAssertTrue(view.reportsDragEnd)
        XCTAssertTrue(view.responds(to: DragEndReporting.selector))
    }
}
