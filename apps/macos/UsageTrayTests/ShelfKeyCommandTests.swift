import AppKit
@testable import UsageTray
import XCTest

/// The keyboard commands a shelf answers while it has focus.
///
/// They live on the shelf rather than in a view so they behave the same
/// whether the collapsed card or the detail view is showing — which is also
/// what makes them testable without either.
@MainActor
final class ShelfKeyCommandTests: XCTestCase {
    private func makeShelf() -> ManagedShelf {
        let manager = ShelfManager(persistence: nil)
        return manager.createDefaultShelf()
    }

    func testCopyingPutsTheShelfOnThePasteboard() {
        let shelf = makeShelf()
        shelf.store.add(ShelfItem(text: "a note worth copying"))

        NSPasteboard.general.clearContents()
        shelf.copyContents()

        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "a note worth copying")
    }

    func testCopyingAnEmptyShelfLeavesThePasteboardAlone() {
        let shelf = makeShelf()
        shelf.store.clear()

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("something the user had", forType: .string)
        shelf.copyContents()

        XCTAssertEqual(
            NSPasteboard.general.string(forType: .string), "something the user had",
            "an empty shelf must not wipe what the user was carrying"
        )
    }

    func testPastingAddsWhatIsOnThePasteboard() {
        let shelf = makeShelf()
        shelf.store.clear()

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("pasted in", forType: .string)
        shelf.pasteIntoShelf()

        let arrived = expectation(description: "the paste lands")
        // ShelfDropLoader reads the pasteboard off the main thread.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { arrived.fulfill() }
        wait(for: [arrived], timeout: 2)

        XCTAssertEqual(shelf.store.items.first?.textContent, "pasted in")
    }

    func testSelectAllSelectsEveryItem() {
        let shelf = makeShelf()
        shelf.store.clear()
        shelf.store.add(ShelfItem(text: "one"))
        shelf.store.add(ShelfItem(text: "two"))

        shelf.selectAll()

        XCTAssertEqual(shelf.selectedItemIDs, Set(shelf.store.items.map(\.id)))
    }

    /// An open shelf is swept rather than wiped — and something dropped on
    /// it while that happens stays.
    func testClearingAnOpenShelfSweepsItAndKeepsWhatArrivesMeanwhile() {
        let shelf = makeShelf()
        shelf.store.clear()
        (0 ..< 14).forEach { shelf.store.add(ShelfItem(text: "item \($0)")) }
        shelf.isExpanded = true

        shelf.clearContents()
        XCTAssertFalse(shelf.store.items.isEmpty, "swept over a few frames, not in one")
        shelf.store.add(ShelfItem(text: "dropped mid-sweep"))

        let swept = expectation(description: "the sweep finishes")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { swept.fulfill() }
        wait(for: [swept], timeout: 2)

        XCTAssertEqual(shelf.store.items.map(\.textContent), ["dropped mid-sweep"])
        shelf.isExpanded = false
    }

    func testClearingEmptiesTheShelf() {
        let shelf = makeShelf()
        shelf.store.add(ShelfItem(text: "one"))
        shelf.store.add(ShelfItem(text: "two"))

        shelf.clearContents()

        XCTAssertTrue(shelf.store.items.isEmpty)
    }
}

/// ← and → on a focused shelf.
///
/// They used to reach whatever app was actually active — the shelf's panel is
/// non-activating, so clicking it didn't take the keyboard and the arrows
/// moved Finder's selection instead of the shelf's.
@MainActor
final class ShelfArrowKeyTests: XCTestCase {
    private func shelf(withItems count: Int) -> ManagedShelf {
        let shelf = ManagedShelf(name: "Shelf", store: ShelfStore(persistence: nil))
        for index in 0 ..< count {
            shelf.store.add(ShelfItem(text: "item \(index)"))
        }
        return shelf
    }

    func testTheFirstPressLandsOnAnItem() {
        let shelf = shelf(withItems: 3)

        shelf.moveSelection(by: 1)
        XCTAssertEqual(shelf.lastSelectedItemID, shelf.store.items.first?.id, "→ starts at the beginning")

        let fresh = self.shelf(withItems: 3)
        fresh.moveSelection(by: -1)
        XCTAssertEqual(fresh.lastSelectedItemID, fresh.store.items.last?.id, "← starts at the end")
    }

    func testArrowsStepOneItemAndStopAtTheEnds() {
        let shelf = shelf(withItems: 3)
        shelf.moveSelection(by: 1) // first

        shelf.moveSelection(by: 1)
        XCTAssertEqual(shelf.lastSelectedItemID, shelf.store.items[1].id)

        shelf.moveSelection(by: -1)
        shelf.moveSelection(by: -1)
        XCTAssertEqual(shelf.lastSelectedItemID, shelf.store.items[0].id, "the first item has nothing before it")
    }

    /// Moving replaces the selection rather than adding to it — the same as
    /// clicking an item without a modifier.
    func testMovingReplacesTheSelection() {
        let shelf = shelf(withItems: 3)
        shelf.selectedItemIDs = Set(shelf.store.items.map(\.id))
        shelf.lastSelectedItemID = shelf.store.items[0].id

        shelf.moveSelection(by: 1)

        XCTAssertEqual(shelf.selectedItemIDs, [shelf.store.items[1].id])
    }

    func testAnEmptyShelfIgnoresTheArrows() {
        let shelf = shelf(withItems: 0)

        shelf.moveSelection(by: 1)

        XCTAssertNil(shelf.lastSelectedItemID)
    }
}
