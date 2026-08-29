import AppKit
@testable import DropoverClone
import XCTest

/// The keyboard commands a shelf answers while it has focus.
///
/// They live on the shelf rather than in a view so they behave the same
/// whether the collapsed card or the detail view is showing — which is also
/// what makes them testable without either.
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

    func testClearingEmptiesTheShelf() {
        let shelf = makeShelf()
        shelf.store.add(ShelfItem(text: "one"))
        shelf.store.add(ShelfItem(text: "two"))

        shelf.clearContents()

        XCTAssertTrue(shelf.store.items.isEmpty)
    }
}
