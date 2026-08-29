@testable import DropoverClone
import XCTest

/// Removing an item used to leave its id in the selection — only the
/// multi-select delete path cleared anything — so the detail header's
/// "n selected" counted rows that no longer existed.
final class ShelfSelectionPruningTests: XCTestCase {
    private struct Fixture {
        let manager: ShelfManager
        let shelf: ManagedShelf
        let first: ShelfItem
        let second: ShelfItem
    }

    private func makeShelfWithTwoItems() -> Fixture {
        let manager = ShelfManager()
        let shelf = manager.createDefaultShelf()
        shelf.store.clear()

        let first = ShelfItem(text: "first")
        let second = ShelfItem(text: "second")
        shelf.store.add(first)
        shelf.store.add(second)
        return Fixture(manager: manager, shelf: shelf, first: first, second: second)
    }

    func testRemovingASelectedItemDropsItFromTheSelection() {
        let fixture = makeShelfWithTwoItems()
        fixture.shelf.selectedItemIDs = [fixture.first.id, fixture.second.id]

        fixture.shelf.store.remove(fixture.first)

        XCTAssertEqual(fixture.shelf.selectedItemIDs, [fixture.second.id])
        XCTAssertEqual(fixture.manager.shelves.count, 1)
    }

    func testClearingTheShelfEmptiesTheSelection() {
        let fixture = makeShelfWithTwoItems()
        fixture.shelf.selectedItemIDs = [fixture.first.id, fixture.second.id]
        fixture.shelf.lastSelectedItemID = fixture.second.id

        fixture.shelf.store.clear()

        XCTAssertTrue(fixture.shelf.selectedItemIDs.isEmpty)
        XCTAssertNil(fixture.shelf.lastSelectedItemID, "the Quick Look anchor must not point at a removed item either")
    }

    func testAnUnaffectedSelectionIsLeftAlone() {
        let fixture = makeShelfWithTwoItems()
        fixture.shelf.selectedItemIDs = [fixture.second.id]
        fixture.shelf.lastSelectedItemID = fixture.second.id

        fixture.shelf.store.remove(fixture.first)

        XCTAssertEqual(fixture.shelf.selectedItemIDs, [fixture.second.id])
        XCTAssertEqual(fixture.shelf.lastSelectedItemID, fixture.second.id)
    }
}
