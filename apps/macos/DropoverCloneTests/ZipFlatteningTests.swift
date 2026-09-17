@testable import DropoverClone
import XCTest

/// Verifies InstantActionsService.compressSync actually flattens paths —
/// i.e. the fix for M2, where the original implementation baked each
/// item's full absolute directory hierarchy into the archive.
final class ZipFlatteningTests: XCTestCase {
    func testArchiveContainsFlatNamesNotAbsolutePaths() throws {
        let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("zip_test_\(UUID().uuidString)")
        let dirA = workDir.appendingPathComponent("dirA")
        let dirB = workDir.appendingPathComponent("dirB")
        let nested = dirB.appendingPathComponent("nested")

        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let fileA = dirA.appendingPathComponent("file1.txt")
        let fileB = dirB.appendingPathComponent("file2.txt")
        let fileNested = nested.appendingPathComponent("file3.txt")
        try "A".write(to: fileA, atomically: true, encoding: .utf8)
        try "B".write(to: fileB, atomically: true, encoding: .utf8)
        try "C".write(to: fileNested, atomically: true, encoding: .utf8)

        let zipURL = try InstantActionsService.compressSync(fileURLs: [fileA, dirB])
        defer { try? FileManager.default.removeItem(at: zipURL) }

        let listing = try listZipEntries(at: zipURL)

        XCTAssertTrue(listing.contains("file1.txt"), "top-level file should appear by its bare name")
        XCTAssertTrue(listing.contains(where: { $0.hasSuffix("nested/file3.txt") }), "a dragged folder should keep its own subtree")
        XCTAssertFalse(listing.contains(where: { $0.contains(workDir.path) }), "no entry should contain the absolute source path")
        XCTAssertFalse(listing.contains(where: { $0.hasPrefix("/") }), "no entry should be rooted at /")
    }

    /// Items are archived under their own names, so two with the same name
    /// used to collide: `zip` replaced the first entry with the second. Every
    /// image snippet is staged as `image.png`, so a shelf of three snippets
    /// zipped to one image.
    func testItemsWithTheSameNameAreAllKept() throws {
        let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("zip_test_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: workDir) }

        var sources: [URL] = []
        for (index, contents) in ["first", "second", "third"].enumerated() {
            let directory = workDir.appendingPathComponent("item\(index)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("image.png")
            try contents.write(to: file, atomically: true, encoding: .utf8)
            sources.append(file)
        }

        let zipURL = try InstantActionsService.compressSync(fileURLs: sources)
        defer { try? FileManager.default.removeItem(at: zipURL) }

        XCTAssertEqual(try listZipEntries(at: zipURL).sorted(), ["image 2.png", "image 3.png", "image.png"])
    }

    func testUniqueArchiveNames() {
        XCTAssertEqual(
            InstantActionsService.uniqueArchiveNames(for: ["a.txt", "Folder", "a.txt", "Folder", "a.txt"]),
            ["a.txt", "Folder", "a 2.txt", "Folder 2", "a 3.txt"]
        )
    }

    /// Shells out to `/usr/bin/unzip -Z1` (names-only listing) rather than
    /// re-implementing zip parsing — this is a test of the real `zip`
    /// process's output, not of our own understanding of the format.
    private func listZipEntries(at url: URL) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-Z1", url.path]

        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let output = String(data: data, encoding: .utf8) ?? ""
        return output.split(separator: "\n").map(String.init)
    }
}

/// Dragging the whole shelf when there is nothing in it to archive.
///
/// This used to fail *after* the drop had been accepted — the destination
/// received "No file items to compress" instead of anything droppable.
final class WholeShelfDragTests: XCTestCase {
    func testATextOnlyShelfDragsAsText() {
        let items = [ShelfItem(text: "first note"), ShelfItem(text: "second note")]

        let provider = ShelfItemDrag.zipProvider(for: items, shelfName: "Notes")

        XCTAssertTrue(provider.canLoadObject(ofClass: NSString.self))
        XCTAssertNil(provider.suggestedName, "there is no archive, so nothing should be named as one")
    }

    func testALinkOnlyShelfDragsAsItsLinks() {
        let items = [
            ShelfItem(url: URL(string: "https://example.com/one")!),
            ShelfItem(url: URL(string: "https://example.com/two")!)
        ]

        let provider = ShelfItemDrag.zipProvider(for: items, shelfName: "Links")

        XCTAssertTrue(provider.canLoadObject(ofClass: NSString.self))
    }

    func testAShelfWithFilesStillDragsAsAnArchive() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("WholeShelfDrag-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let file = scratch.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: file)

        let provider = ShelfItemDrag.zipProvider(for: [ShelfItem(url: file)], shelfName: "Files")

        XCTAssertEqual(provider.suggestedName, "Files.zip")
    }

    func testAnItemsTextContribution() {
        XCTAssertEqual(ShelfItem(text: "snippet").textForDragOut, "snippet")
        XCTAssertEqual(
            ShelfItem(url: URL(string: "https://example.com")!).textForDragOut,
            "https://example.com"
        )
        XCTAssertNil(ShelfItem(url: URL(fileURLWithPath: "/tmp/x.txt")).textForDragOut)
    }
}
