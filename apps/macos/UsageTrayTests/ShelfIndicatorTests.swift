@testable import UsageTray
import XCTest

/// Telling pinned shelves apart.
///
/// Pinning is how two shelves come to be on screen at the same time — a
/// pinned one stays put and the next shake opens a new one — so two
/// identical cards are exactly the wrong outcome.
@MainActor
final class ShelfIndicatorTests: XCTestCase {
    func testPinningGivesAShelfAColourOfItsOwn() {
        let manager = ShelfManager(persistence: nil)
        let first = manager.createDefaultShelf()
        let second = manager.createShelf()

        first.isPinned = true
        second.isPinned = true

        XCTAssertTrue(first.colour.isTinted)
        XCTAssertTrue(second.colour.isTinted)
        XCTAssertNotEqual(first.colour, second.colour, "two pinned shelves must not look the same")
    }

    /// A colour the user picked is theirs; pinning doesn't overrule it.
    func testPinningLeavesAColourTheUserChose() {
        let manager = ShelfManager(persistence: nil)
        let shelf = manager.createDefaultShelf()
        shelf.colour = .pink

        shelf.isPinned = true

        XCTAssertEqual(shelf.colour, .pink)
    }

    func testAnUnpinnedShelfWithNoColourShowsNoIndicator() {
        let shelf = ManagedShelf(name: "Shelf", store: ShelfStore(persistence: nil))

        XCTAssertNil(shelf.indicatorColour)

        shelf.colour = .blue
        XCTAssertNotNil(shelf.indicatorColour)
    }

    func testTheFirstUnusedColourSkipsWhatIsTaken() {
        let palette = ShelfColour.distinguishable

        XCTAssertEqual(ShelfColour.firstUnused(among: []), palette[0])
        XCTAssertEqual(ShelfColour.firstUnused(among: [palette[0]]), palette[1])
        XCTAssertEqual(ShelfColour.firstUnused(among: [palette[0], palette[2]]), palette[1])
    }

    /// Past the point where colour is what you are navigating by, it starts
    /// again rather than leaving a shelf unmarked.
    func testEveryColourTakenStartsOver() {
        XCTAssertEqual(
            ShelfColour.firstUnused(among: ShelfColour.distinguishable),
            ShelfColour.distinguishable[0]
        )
    }
}

/// The name a shelf shows is the name that leaves with the file.
@MainActor
final class DragOutNameTests: XCTestCase {
    func testAnItemDraggedOutCarriesItsName() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("DragOutName-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: scratch) }
        let file = scratch.appendingPathComponent("holiday photo.png")
        try Data("pretend png".utf8).write(to: file)

        let provider = ShelfItemDrag.provider(for: ShelfItem(url: file))

        XCTAssertEqual(
            provider.suggestedName,
            "holiday photo.png",
            "without this macOS invents a name from the type — 'PNG image.png'"
        )
    }
}
