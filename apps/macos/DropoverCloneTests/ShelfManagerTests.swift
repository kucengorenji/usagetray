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
}
