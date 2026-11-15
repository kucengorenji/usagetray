import AppKit
@testable import UsageTray
import XCTest

@MainActor
final class ShelfStoreDedupTests: XCTestCase {
    func testAddingTheSameTextTwiceIsIgnored() {
        let store = ShelfStore(persistence: nil)
        store.add(ShelfItem(text: "duplicate note"))
        store.add(ShelfItem(text: "duplicate note"))

        XCTAssertEqual(store.items.count, 1)
    }

    func testAddingDifferentTextIsNotDeduped() {
        let store = ShelfStore(persistence: nil)
        store.add(ShelfItem(text: "note one"))
        store.add(ShelfItem(text: "note two"))

        XCTAssertEqual(store.items.count, 2)
    }

    func testAddingTheSameURLTwiceIsIgnored() {
        let store = ShelfStore(persistence: nil)
        let link = URL(string: "https://example.com/page")!
        store.add(ShelfItem(url: link))
        store.add(ShelfItem(url: link))

        XCTAssertEqual(store.items.count, 1)
    }

    func testAddingTheSameFilePathTwiceIsIgnored() {
        let store = ShelfStore(persistence: nil)
        let path = URL(fileURLWithPath: "/tmp/does-not-need-to-exist-for-dedup.txt")
        store.add(ShelfItem(url: path))
        store.add(ShelfItem(url: path))

        XCTAssertEqual(store.items.count, 1)
    }

    func testAddingTwoDifferentImagesIsNotDeduped() {
        let store = ShelfStore(persistence: nil)
        let red = solidColorImage(.red)
        let blue = solidColorImage(.blue)

        store.add(ShelfItem(image: red))
        store.add(ShelfItem(image: blue))

        XCTAssertEqual(store.items.count, 2)

        for item in store.items {
            ShelfStagingService.shared.removeStaged(itemID: item.id)
        }
    }

    /// A picture turned away as a duplicate used to leave its staged copy
    /// on disk until the next launch.
    func testARejectedDuplicateLeavesNoStagedCopyBehind() throws {
        let store = ShelfStore(persistence: nil)
        let image = solidColorImage(.orange)
        store.add(ShelfItem(image: image))
        let duplicate = ShelfItem(image: image)
        let stagedCopy = try XCTUnwrap(duplicate.stagedURL)

        XCTAssertFalse(store.add(duplicate))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagedCopy.path))

        for item in store.items {
            ShelfStagingService.shared.removeStaged(itemID: item.id)
        }
    }

    func testAddingTheSamePixelsTwiceIsDeduped() {
        let store = ShelfStore(persistence: nil)
        let image = solidColorImage(.green)

        store.add(ShelfItem(image: image))
        store.add(ShelfItem(image: image))

        XCTAssertEqual(store.items.count, 1)

        for item in store.items {
            ShelfStagingService.shared.removeStaged(itemID: item.id)
        }
    }

    private func solidColorImage(_ color: NSColor) -> NSImage {
        let size = NSSize(width: 4, height: 4)
        let image = NSImage(size: size)
        image.lockFocus()
        color.setFill()
        NSRect(origin: .zero, size: size).fill()
        image.unlockFocus()
        return image
    }
}

/// Moving an item to another shelf.
///
/// The move used to add the item to the new shelf and then `remove` it from
/// the old one — and `remove` deletes the item's staged copy, which the item
/// still pointed at on its new shelf. An image snippet, which has no source
/// to fall back to, arrived broken.
@MainActor
final class ShelfStoreHandOffTests: XCTestCase {
    func testDetachingKeepsTheStagedCopyForTheItemsNewShelf() throws {
        let item = ShelfItem(image: NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        })
        let stagedURL = try XCTUnwrap(item.stagedURL)
        let source = ShelfStore(persistence: nil)
        let destination = ShelfStore(persistence: nil)
        defer { destination.remove(item) }

        source.add(item)
        source.detach(item)
        destination.add(item)

        XCTAssertTrue(source.items.isEmpty)
        XCTAssertEqual(destination.items.map(\.id), [item.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagedURL.path), "the moved item's file must survive the move")
    }
}
