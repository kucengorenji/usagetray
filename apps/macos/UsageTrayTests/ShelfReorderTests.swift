@testable import UsageTray
import XCTest

/// Rubber-band selection, where a dragged item lands, and a drag back onto
/// its own shelf being a reorder rather than a second copy.
@MainActor
final class ShelfReorderTests: XCTestCase {
    /// Three 100x120 tiles a row, 10pt apart — the grid's shape.
    private func gridFrames(count: Int) -> [(index: Int, frame: CGRect)] {
        (0 ..< count).map { index in
            (index, CGRect(x: CGFloat(index % 3) * 110, y: CGFloat(index / 3) * 130, width: 100, height: 120))
        }
    }

    func testDroppingLeftOfATileGoesBeforeIt() {
        XCTAssertEqual(ShelfGridGeometry.insertionIndex(for: CGPoint(x: 115, y: 60), frames: gridFrames(count: 6), vertical: false), 1)
    }

    func testDroppingRightOfTheLastTileInARowGoesAfterIt() {
        XCTAssertEqual(ShelfGridGeometry.insertionIndex(for: CGPoint(x: 300, y: 60), frames: gridFrames(count: 6), vertical: false), 3)
    }

    func testTheStartOfTheSecondRowComesAfterTheWholeFirstRow() {
        XCTAssertEqual(ShelfGridGeometry.insertionIndex(for: CGPoint(x: 5, y: 190), frames: gridFrames(count: 6), vertical: false), 3)
    }

    func testAboveEverythingIsTheStart() {
        XCTAssertEqual(ShelfGridGeometry.insertionIndex(for: CGPoint(x: 5, y: -5), frames: gridFrames(count: 6), vertical: false), 0)
    }

    /// The grid is lazy: rows scrolled away have no frames. Counting from the
    /// last visible item before the point keeps the index right anyway.
    func testOnlySomeItemsOnScreenStillGivesTheRealIndex() {
        let visible = gridFrames(count: 12).filter { $0.index >= 6 }
        XCTAssertEqual(ShelfGridGeometry.insertionIndex(for: CGPoint(x: 115, y: 320), frames: visible, vertical: false), 7)
        XCTAssertEqual(ShelfGridGeometry.insertionIndex(for: CGPoint(x: 5, y: 250), frames: visible, vertical: false), 6)
    }

    func testAListOrdersByHeight() {
        let rows = (0 ..< 3).map { (index: $0, frame: CGRect(x: 0, y: CGFloat($0) * 40, width: 380, height: 34)) }
        XCTAssertEqual(ShelfGridGeometry.insertionIndex(for: CGPoint(x: 370, y: 10), frames: rows, vertical: true), 0)
        XCTAssertEqual(ShelfGridGeometry.insertionIndex(for: CGPoint(x: 5, y: 30), frames: rows, vertical: true), 1)
    }

    func testARubberBandSelectsWhatItTouches() {
        let a = UUID(), b = UUID(), c = UUID()
        let frames = [a: CGRect(x: 0, y: 0, width: 100, height: 100), b: CGRect(x: 110, y: 0, width: 100, height: 100), c: CGRect(x: 0, y: 200, width: 100, height: 100)]
        XCTAssertEqual(ShelfGridGeometry.items(in: CGRect(x: 50, y: 50, width: 100, height: 20), frames: frames), [a, b])
    }

    // MARK: - The store

    private func store(_ names: [String]) -> ShelfStore {
        let store = ShelfStore(persistence: nil)
        names.forEach { store.add(ShelfItem(text: $0)) }
        return store
    }

    private func names(_ store: ShelfStore) -> [String] {
        store.items.compactMap(\.textContent)
    }

    func testMovingAnItemForward() {
        let store = store(["a", "b", "c", "d"])
        store.move([store.items[0].id], to: 3)
        XCTAssertEqual(names(store), ["b", "c", "a", "d"])
    }

    func testMovingAnItemToTheEnd() {
        let store = store(["a", "b", "c"])
        store.move([store.items[0].id], to: 3)
        XCTAssertEqual(names(store), ["b", "c", "a"])
    }

    func testMovingASelectionBackKeepsItsOrder() {
        let store = store(["a", "b", "c", "d"])
        store.move([store.items[3].id, store.items[2].id], to: 0)
        XCTAssertEqual(names(store), ["c", "d", "a", "b"])
    }

    func testDroppingAnItemOntoItsOwnPlaceChangesNothing() {
        let store = store(["a", "b", "c"])
        store.move([store.items[1].id], to: 2)
        XCTAssertEqual(names(store), ["a", "b", "c"])
    }

    /// Dragged back onto its own shelf, an item arrives as its staged copy.
    func testAnItemArrivingAsItsOwnStagedCopyIsNotAddedAgain() throws {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("reorder-\(UUID().uuidString).txt")
        try "x".write(to: staging, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: staging) }
        let store = ShelfStore(persistence: nil)
        var item = ShelfItem(url: URL(fileURLWithPath: "/Users/someone/Downloads/x.txt"))
        item.stagedURL = staging
        store.add(item)

        XCTAssertFalse(store.add(ShelfItem(url: staging)))
        XCTAssertEqual(store.items.count, 1)
    }
}
