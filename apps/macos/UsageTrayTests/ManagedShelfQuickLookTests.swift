@testable import UsageTray
import XCTest

@MainActor
final class ManagedShelfQuickLookTests: XCTestCase {
    private func makeShelf() -> ManagedShelf {
        ManagedShelf(name: "Test", store: ShelfStore(persistence: nil))
    }

    func testQuickLookURLsExcludeTextItems() {
        let shelf = makeShelf()
        let fileURL = URL(fileURLWithPath: "/tmp/does-not-need-to-exist.txt")

        shelf.store.add(ShelfItem(text: "just a note"))
        shelf.store.add(ShelfItem(url: fileURL))

        XCTAssertEqual(shelf.quickLookURLs, [fileURL])
    }

    func testSelectedIndexDefaultsToZeroWithNoSelection() {
        let shelf = makeShelf()
        shelf.store.add(ShelfItem(url: URL(fileURLWithPath: "/tmp/a.txt")))
        shelf.store.add(ShelfItem(url: URL(fileURLWithPath: "/tmp/b.txt")))

        XCTAssertEqual(shelf.quickLookSelectedIndex, 0)
    }

    func testSelectedIndexTracksSelectionAmongPreviewableItems() {
        let shelf = makeShelf()
        shelf.store.add(ShelfItem(text: "a note, not previewable"))
        let second = ShelfItem(url: URL(fileURLWithPath: "/tmp/a.txt"))
        let third = ShelfItem(url: URL(fileURLWithPath: "/tmp/b.txt"))
        shelf.store.add(second)
        shelf.store.add(third)

        shelf.lastSelectedItemID = third.id

        // The text item isn't in quickLookURLs, so `third` is at index 1
        // among the previewable items, not index 2 among all items.
        XCTAssertEqual(shelf.quickLookSelectedIndex, 1)
    }
}
