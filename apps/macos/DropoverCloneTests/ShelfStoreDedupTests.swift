import AppKit
@testable import DropoverClone
import XCTest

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
