@testable import UsageTray
import XCTest

/// The file operations behind the shelf's actions menu.
@MainActor
final class ShelfActionsServiceTests: XCTestCase {
    private func scratchDirectory() throws -> URL {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShelfActions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: scratch) }
        return scratch
    }

    private func file(named name: String, in directory: URL, contents: String = "x") throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    func testCopyingLeavesTheOriginalsWhereTheyAre() throws {
        let scratch = try scratchDirectory()
        let source = try file(named: "note.txt", in: scratch)
        let destination = scratch.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        XCTAssertEqual(ShelfActionsService.copy([source], into: destination), 1)

        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("note.txt").path))
    }

    func testMovingTakesTheFileWithIt() throws {
        let scratch = try scratchDirectory()
        let source = try file(named: "note.txt", in: scratch)
        let destination = scratch.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        XCTAssertEqual(ShelfActionsService.move([source], into: destination), 1)

        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("note.txt").path))
    }

    /// Nothing at the destination is ever overwritten — the copy lands
    /// beside it, the way Finder does it.
    func testAnExistingFileAtTheDestinationIsNotOverwritten() throws {
        let scratch = try scratchDirectory()
        let source = try file(named: "note.txt", in: scratch, contents: "new")
        let destination = scratch.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let existing = try file(named: "note.txt", in: destination, contents: "old")

        ShelfActionsService.copy([source], into: destination)

        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "old")
        let beside = destination.appendingPathComponent("note 2.txt")
        XCTAssertEqual(try String(contentsOf: beside, encoding: .utf8), "new")
    }

    func testPathsAreOnePerLine() {
        let paths = ShelfActionsService.paths(of: [
            URL(fileURLWithPath: "/tmp/one.txt"),
            URL(fileURLWithPath: "/tmp/two.txt")
        ])

        XCTAssertEqual(paths, "/tmp/one.txt\n/tmp/two.txt")
    }

    func testTrashingMovesTheFileOutOfTheWayWithoutDeletingIt() throws {
        let scratch = try scratchDirectory()
        let doomed = try file(named: "trash-me.txt", in: scratch)

        XCTAssertEqual(ShelfActionsService.moveToTrash([doomed]), 1)

        XCTAssertFalse(FileManager.default.fileExists(atPath: doomed.path))
    }
}

/// Renaming a shelf's worth of files at once.
@MainActor
final class BatchRenameTests: XCTestCase {
    func testFilesAreNumberedAndKeepTheirExtensions() {
        let names = BatchRename.names(base: "Holiday", forFilesNamed: ["a.jpg", "b.png", "c.jpg"])

        XCTAssertEqual(names, ["Holiday 1.jpg", "Holiday 2.png", "Holiday 3.jpg"])
    }

    /// 01…12, not 1, 10, 11, 12, 2 — the reason to pad at all is so they
    /// sort the way they are numbered.
    func testNumberingIsPaddedToTheWidestIndex() {
        let originals = (1 ... 12).map { "file\($0).txt" }

        let names = BatchRename.names(base: "Shot", forFilesNamed: originals)

        XCTAssertEqual(names.first, "Shot 01.txt")
        XCTAssertEqual(names.last, "Shot 12.txt")
    }

    func testASingleFileIsNotNumbered() {
        XCTAssertEqual(BatchRename.names(base: "Invoice", forFilesNamed: ["scan.pdf"]), ["Invoice.pdf"])
    }

    func testAFileWithNoExtensionStaysThatWay() {
        XCTAssertEqual(BatchRename.names(base: "Notes", forFilesNamed: ["README"]), ["Notes"])
    }

    /// An empty name means "changed my mind", not "rename everything to a
    /// number".
    func testAnEmptyNameChangesNothing() {
        let originals = ["a.jpg", "b.jpg"]

        XCTAssertEqual(BatchRename.names(base: "   ", forFilesNamed: originals), originals)
    }
}
