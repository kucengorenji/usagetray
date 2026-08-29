@testable import DropoverClone
import XCTest

/// Every shelf survives a quit now, not only the first one.
///
/// Extra shelves used to be session-only by design — they existed to give you
/// another surface to drag into right now. Once the status menu listed them
/// and closed ones could be reopened, being the only thing that evaporated
/// made them the odd part rather than the light one.
final class ShelfPersistenceTests: XCTestCase {
    private var directory: URL!
    private var persistence: ShelfPersistenceService!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PersistenceTests-\(UUID().uuidString)", isDirectory: true)
        persistence = ShelfPersistenceService(directory: directory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeRecord(name: String, colour: ShelfColour? = nil, pinned: Bool = false) -> PersistedShelf {
        PersistedShelf(
            id: UUID(),
            name: name,
            hasCustomName: true,
            isPinned: pinned,
            colourName: colour?.rawValue,
            items: [ShelfItem(text: "on \(name)")]
        )
    }

    func testShelvesComeBackWithTheirNameColourAndPin() {
        persistence.saveShelves([makeRecord(name: "Invoices", colour: .orange, pinned: true)])
        persistence.flush()

        let restored = persistence.loadShelves()

        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored.first?.name, "Invoices")
        XCTAssertEqual(restored.first?.colourName, ShelfColour.orange.rawValue)
        XCTAssertEqual(restored.first?.isPinned, true)
    }

    func testSeveralShelvesAllComeBack() {
        persistence.saveShelves([makeRecord(name: "One"), makeRecord(name: "Two"), makeRecord(name: "Three")])
        persistence.flush()

        XCTAssertEqual(persistence.loadShelves().count, 3)
    }

    /// An empty shelf is not worth restoring — it would come back as a blank
    /// card the user has to close.
    func testEmptyShelvesAreNotRestored() {
        var empty = makeRecord(name: "Nothing")
        empty.items = []
        persistence.saveShelves([empty, makeRecord(name: "Something")])
        persistence.flush()

        let restored = persistence.loadShelves()

        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored.first?.name, "Something")
    }

    /// The upgrade path: whatever was on the single pre-2.2 shelf is carried
    /// over rather than silently dropped.
    func testThePreviousSingleShelfFileIsMigrated() {
        persistence.save([ShelfItem(text: "from the old file")])
        persistence.flush()

        let restored = persistence.loadShelves()

        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored.first?.items.first?.textContent, "from the old file")
    }

    func testNothingSavedMeansNothingRestored() {
        XCTAssertTrue(persistence.loadShelves().isEmpty)
    }

    // MARK: - Colour

    func testTheDefaultColourIsNotTreatedAsAChoice() {
        XCTAssertFalse(ShelfColour.default.isTinted, "a single shelf should look like the app, not like a decision")
        for colour in ShelfColour.allCases where colour != .default {
            XCTAssertTrue(colour.isTinted)
        }
    }

    func testEveryColourHasItsOwnNameAndSymbol() {
        XCTAssertEqual(Set(ShelfColour.allCases.map(\.displayName)).count, ShelfColour.allCases.count)
        XCTAssertEqual(Set(ShelfColour.allCases.map(\.menuSymbol)).count, ShelfColour.allCases.count)
    }
}
