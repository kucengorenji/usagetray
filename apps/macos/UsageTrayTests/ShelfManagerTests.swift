@testable import UsageTray
import XCTest

@MainActor
final class ShelfManagerTests: XCTestCase {
    func testSummonReusesUnpinnedShelf() {
        let manager = ShelfManager(persistence: nil)
        manager.createDefaultShelf()

        let first = manager.summonShelf()
        let second = manager.summonShelf()

        XCTAssertTrue(first === second, "summonShelf() should reuse the same shelf while it isn't pinned")
        XCTAssertEqual(manager.shelves.count, 1)
    }

    func testPinningTheDefaultShelfSpawnsANewOneOnNextSummon() {
        let manager = ShelfManager(persistence: nil)
        let defaultShelf = manager.createDefaultShelf()
        defaultShelf.isPinned = true

        let summoned = manager.summonShelf()

        XCTAssertFalse(summoned === defaultShelf, "a pinned shelf must not be reused")
        XCTAssertEqual(manager.shelves.count, 2)
        XCTAssertEqual(summoned.name, "Shelf 2")
    }

    func testDefaultShelfIsAlwaysTheFirstCreated() {
        let manager = ShelfManager(persistence: nil)
        let defaultShelf = manager.createDefaultShelf()
        defaultShelf.isPinned = true
        _ = manager.summonShelf() // spawns a second shelf

        XCTAssertTrue(manager.defaultShelf === defaultShelf)
    }

    // MARK: - Which shelf a reopen gesture targets

    // The three ways of asking for a shelf used to disagree about which one
    // they meant, so files dropped onto the menu bar icon (a new shelf) went
    // missing the moment you clicked that same icon to get them back — it
    // opened the empty default shelf instead.

    func testReopenTargetsTheDefaultShelfWhenNothingElseHasBeenUsed() {
        let manager = ShelfManager(persistence: nil)
        let defaultShelf = manager.createDefaultShelf()

        XCTAssertTrue(manager.shelfToReopen === defaultShelf)
    }

    func testReopenTargetsTheShelfADropCreated() {
        let manager = ShelfManager(persistence: nil)
        manager.createDefaultShelf()

        // What a drop onto the menu bar icon or the notch does.
        let dropped = manager.createShelf()
        dropped.store.add(ShelfItem(text: "dropped file"))

        XCTAssertTrue(manager.shelfToReopen === dropped, "reopening should find the shelf holding what was just dropped, not the empty default")
    }

    func testReopenFollowsTheMostRecentlySummonedShelf() {
        let manager = ShelfManager(persistence: nil)
        let defaultShelf = manager.createDefaultShelf()
        let dropped = manager.createShelf()
        XCTAssertTrue(manager.shelfToReopen === dropped)

        defaultShelf.isPinned = false
        dropped.isPinned = true
        let summoned = manager.summonShelf() // skips the pinned one

        XCTAssertTrue(summoned === defaultShelf)
        XCTAssertTrue(manager.shelfToReopen === defaultShelf, "shaking makes that shelf the one a later hotkey press reopens")
    }

    func testDiscardingTheActiveShelfFallsBackToTheDefault() {
        let manager = ShelfManager(persistence: nil)
        let defaultShelf = manager.createDefaultShelf()
        let extra = manager.createShelf()
        XCTAssertTrue(manager.shelfToReopen === extra)

        manager.discardIfEmpty(extra)

        XCTAssertTrue(manager.shelfToReopen === defaultShelf, "a torn-down shelf must not stay the reopen target")
    }

    // MARK: - Drops onto the menu bar / notch

    // These used to call createShelf() unconditionally, so adding three files
    // one at a time left them on three different shelves.

    func testRepeatedExternalDropsLandOnTheSameShelf() {
        let manager = ShelfManager(persistence: nil)
        manager.createDefaultShelf()

        let first = manager.summonShelf()
        first.store.add(ShelfItem(text: "one"))
        let second = manager.summonShelf()
        second.store.add(ShelfItem(text: "two"))

        XCTAssertTrue(first === second)
        XCTAssertEqual(manager.shelves.count, 1)
        XCTAssertEqual(first.store.items.count, 2)
    }

    func testAPinnedShelfStillGetsADropAShelfOfItsOwn() {
        let manager = ShelfManager(persistence: nil)
        let pinned = manager.createDefaultShelf()
        pinned.store.add(ShelfItem(text: "keep"))
        pinned.isPinned = true

        let fresh = manager.summonShelf()

        XCTAssertFalse(fresh === pinned, "pinning is the deliberate way to say \"start me a new shelf\"")
        XCTAssertEqual(pinned.store.items.count, 1)
    }

    // MARK: - Where a drop lands (DropDestination)

    // Dropover makes this a setting rather than a rule, which settled the
    // argument this project had: creating one shelf per drop scattered items
    // across shelves nobody could find again.

    func testLastActiveKeepsEverythingOnOneShelf() {
        let manager = ShelfManager(persistence: nil)
        manager.createDefaultShelf()

        let first = manager.shelfForDrop(destination: .lastActive)
        first.store.add(ShelfItem(text: "one"))
        let second = manager.shelfForDrop(destination: .lastActive)

        XCTAssertTrue(first === second)
        XCTAssertEqual(manager.shelves.count, 1)
    }

    func testNewEachTimeStartsAShelfPerDrop() {
        let manager = ShelfManager(persistence: nil)
        manager.createDefaultShelf()

        let first = manager.shelfForDrop(destination: .newEachTime)
        let second = manager.shelfForDrop(destination: .newEachTime)

        XCTAssertFalse(first === second)
        XCTAssertEqual(manager.shelves.count, 3) // default + two
    }

    func testVisibleStartsAShelfWhenNothingIsOnScreen() {
        let manager = ShelfManager(persistence: nil)
        let defaultShelf = manager.createDefaultShelf()
        // Nothing has been shown, so no panel is visible.
        let dropped = manager.shelfForDrop(destination: .visible)

        XCTAssertFalse(dropped === defaultShelf, "with nothing on screen there is no shelf to join")
    }

    func testEveryDestinationHasItsOwnWording() {
        let names = Set(DropDestination.allCases.map(\.displayName))

        XCTAssertEqual(names.count, DropDestination.allCases.count)
    }

    // MARK: - Getting a shelf back

    func testReopeningBringsBackWhatWasOnTheClosedShelf() {
        let manager = ShelfManager(persistence: nil)
        manager.createDefaultShelf()
        let shelf = manager.createShelf()
        shelf.store.add(ShelfItem(text: "one"))
        shelf.store.add(ShelfItem(text: "two"))

        manager.noteClosing(shelf)
        let reopened = manager.reopenLastClosed()

        XCTAssertEqual(reopened?.store.items.count, 2)
        XCTAssertTrue(manager.shelfToReopen === reopened)
    }

    /// Reopening used to rebuild the contents on a second shelf, leaving two
    /// shelves sharing item IDs — and so staged files, which removing an item
    /// from either one deleted for both.
    func testReopeningBringsBackTheSameShelfRatherThanACopy() {
        let manager = ShelfManager(persistence: nil)
        manager.createDefaultShelf()
        let shelf = manager.createShelf()
        shelf.store.add(ShelfItem(text: "one"))
        let shelfCount = manager.shelves.count

        manager.noteClosing(shelf)
        let reopened = manager.reopenLastClosed()

        XCTAssertTrue(reopened === shelf)
        XCTAssertEqual(manager.shelves.count, shelfCount, "no second shelf holding the same items")
    }

    func testAClosedShelfEmptiedSinceIsNotReopened() {
        let manager = ShelfManager(persistence: nil)
        manager.createDefaultShelf()
        let shelf = manager.createShelf()
        shelf.store.add(ShelfItem(text: "one"))
        manager.noteClosing(shelf)

        shelf.store.clear()

        XCTAssertFalse(manager.canReopenLastClosed)
    }

    func testAnEmptyShelfIsNotWorthReopening() {
        let manager = ShelfManager(persistence: nil)
        let shelf = manager.createDefaultShelf()

        manager.noteClosing(shelf)

        XCTAssertFalse(manager.canReopenLastClosed)
        XCTAssertNil(manager.reopenLastClosed())
    }

    func testReopeningOnlyWorksOnce() {
        let manager = ShelfManager(persistence: nil)
        manager.createDefaultShelf()
        let shelf = manager.createShelf()
        shelf.store.add(ShelfItem(text: "one"))
        manager.noteClosing(shelf)

        XCTAssertNotNil(manager.reopenLastClosed())
        XCTAssertNil(manager.reopenLastClosed(), "the same contents must not come back twice")
    }

    func testClosingAllLeavesPinnedShelvesAlone() {
        let manager = ShelfManager(persistence: nil)
        let pinned = manager.createDefaultShelf()
        pinned.store.add(ShelfItem(text: "keep"))
        pinned.isPinned = true
        let extra = manager.createShelf()
        extra.store.add(ShelfItem(text: "close me"))

        manager.closeAll()

        XCTAssertTrue(manager.shelves.contains { $0 === pinned })
        XCTAssertEqual(pinned.store.items.count, 1, "a pinned shelf keeps its contents")
        XCTAssertTrue(manager.canReopenLastClosed, "what was closed is still recoverable")
    }

    // MARK: - discardIfEmpty

    func testDiscardIfEmptyKeepsAShelfWithADropStillLoading() {
        let manager = ShelfManager(persistence: nil)
        let defaultShelf = manager.createDefaultShelf()
        defaultShelf.isPinned = true
        let extra = manager.summonShelf()

        // ShelfDropLoader reads its providers asynchronously, so the store is
        // still empty here even though a drop has already landed.
        extra.pendingDropCount = 1
        manager.discardIfEmpty(extra)

        XCTAssertEqual(manager.shelves.count, 2, "discarding mid-drop would throw away everything the drop was about")
        XCTAssertNotNil(extra.panel?.contentView)
    }

    // Leak fix: repeated pin+shake without using the resulting shelf used to
    // accumulate a full panel + SwiftUI view tree per cycle, forever, for
    // the rest of the app's run.

    func testDiscardIfEmptyRemovesAnEmptyExtraShelf() {
        let manager = ShelfManager(persistence: nil)
        let defaultShelf = manager.createDefaultShelf()
        defaultShelf.isPinned = true
        let extra = manager.summonShelf()

        manager.discardIfEmpty(extra)

        XCTAssertEqual(manager.shelves.count, 1)
        XCTAssertFalse(manager.shelves.contains { $0 === extra })
    }

    func testDiscardIfEmptyKeepsAShelfThatHasItems() {
        let manager = ShelfManager(persistence: nil)
        let defaultShelf = manager.createDefaultShelf()
        defaultShelf.isPinned = true
        let extra = manager.summonShelf()
        extra.store.add(ShelfItem(text: "keep me"))

        manager.discardIfEmpty(extra)

        XCTAssertEqual(manager.shelves.count, 2, "a shelf with items should stay reachable so shaking again finds it, not an empty new one")
    }

    func testDiscardIfEmptyNeverRemovesTheDefaultShelf() {
        let manager = ShelfManager(persistence: nil)
        let defaultShelf = manager.createDefaultShelf()

        manager.discardIfEmpty(defaultShelf)

        XCTAssertEqual(manager.shelves.count, 1)
    }

    func testDiscardIfEmptyReleasesThePanelsContent() {
        let manager = ShelfManager(persistence: nil)
        let defaultShelf = manager.createDefaultShelf()
        defaultShelf.isPinned = true
        let extra = manager.summonShelf()
        let panel = extra.panel

        manager.discardIfEmpty(extra)

        XCTAssertNil(panel?.contentView, "teardownContent() should have released the panel's SwiftUI content")
    }
}

/// What the launch sweep of the staging directory keeps.
///
/// It used to keep only the default shelf's items. Once every shelf was
/// restored at launch, that deleted the staged files of every other shelf on
/// each start — image snippets broke outright, and files whose source was
/// gone (a Mail attachment) were lost.
@MainActor
final class ShelfManagerLiveItemTests: XCTestCase {
    func testLiveItemsCoverEveryShelfNotOnlyTheDefault() {
        let manager = ShelfManager(persistence: nil)
        let defaultShelf = manager.createDefaultShelf()
        let extra = manager.createShelf()
        let onDefault = ShelfItem(text: "on the default shelf")
        let onExtra = ShelfItem(text: "on an extra shelf")
        defaultShelf.store.add(onDefault)
        extra.store.add(onExtra)

        XCTAssertEqual(manager.liveItemIDs, [onDefault.id, onExtra.id])
    }
}
