@testable import DropoverClone
import XCTest

final class ShelfManagerTests: XCTestCase {
    func testSummonReusesUnpinnedShelf() {
        let manager = ShelfManager()
        manager.createDefaultShelf()

        let first = manager.summonShelf()
        let second = manager.summonShelf()

        XCTAssertTrue(first === second, "summonShelf() should reuse the same shelf while it isn't pinned")
        XCTAssertEqual(manager.shelves.count, 1)
    }

    func testPinningTheDefaultShelfSpawnsANewOneOnNextSummon() {
        let manager = ShelfManager()
        let defaultShelf = manager.createDefaultShelf()
        defaultShelf.isPinned = true

        let summoned = manager.summonShelf()

        XCTAssertFalse(summoned === defaultShelf, "a pinned shelf must not be reused")
        XCTAssertEqual(manager.shelves.count, 2)
        XCTAssertEqual(summoned.name, "Shelf 2")
    }

    func testDefaultShelfIsAlwaysTheFirstCreated() {
        let manager = ShelfManager()
        let defaultShelf = manager.createDefaultShelf()
        defaultShelf.isPinned = true
        _ = manager.summonShelf() // spawns a second shelf

        XCTAssertTrue(manager.defaultShelf === defaultShelf)
    }

    // MARK: - discardIfEmpty

    // Leak fix: repeated pin+shake without using the resulting shelf used to
    // accumulate a full panel + SwiftUI view tree per cycle, forever, for
    // the rest of the app's run.

    func testDiscardIfEmptyRemovesAnEmptyExtraShelf() {
        let manager = ShelfManager()
        let defaultShelf = manager.createDefaultShelf()
        defaultShelf.isPinned = true
        let extra = manager.summonShelf()

        manager.discardIfEmpty(extra)

        XCTAssertEqual(manager.shelves.count, 1)
        XCTAssertFalse(manager.shelves.contains { $0 === extra })
    }

    func testDiscardIfEmptyKeepsAShelfThatHasItems() {
        let manager = ShelfManager()
        let defaultShelf = manager.createDefaultShelf()
        defaultShelf.isPinned = true
        let extra = manager.summonShelf()
        extra.store.add(ShelfItem(text: "keep me"))

        manager.discardIfEmpty(extra)

        XCTAssertEqual(manager.shelves.count, 2, "a shelf with items should stay reachable so shaking again finds it, not an empty new one")
    }

    func testDiscardIfEmptyNeverRemovesTheDefaultShelf() {
        let manager = ShelfManager()
        let defaultShelf = manager.createDefaultShelf()

        manager.discardIfEmpty(defaultShelf)

        XCTAssertEqual(manager.shelves.count, 1)
    }

    func testDiscardIfEmptyReleasesThePanelsContent() {
        let manager = ShelfManager()
        let defaultShelf = manager.createDefaultShelf()
        defaultShelf.isPinned = true
        let extra = manager.summonShelf()
        let panel = extra.panel

        manager.discardIfEmpty(extra)

        XCTAssertNil(panel?.contentView, "teardownContent() should have released the panel's SwiftUI content")
    }
}
