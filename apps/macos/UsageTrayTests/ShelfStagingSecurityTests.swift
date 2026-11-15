@testable import UsageTray
import XCTest

@MainActor
final class ShelfStagingSecurityTests: XCTestCase {
    func testSanitizedFilenameStripsDirectoryTraversal() {
        XCTAssertEqual(ShelfStagingService.sanitizedFilename("../../../../tmp/evil"), "tmp-evil")
        XCTAssertEqual(ShelfStagingService.sanitizedFilename(".."), "Untitled")
        XCTAssertEqual(ShelfStagingService.sanitizedFilename("/"), "Untitled")
        XCTAssertEqual(ShelfStagingService.sanitizedFilename("../../"), "Untitled")
    }

    func testSanitizedFilenameLeavesOrdinaryNamesAlone() {
        XCTAssertEqual(ShelfStagingService.sanitizedFilename("report.pdf"), "report.pdf")
        XCTAssertEqual(ShelfStagingService.sanitizedFilename("My File 2026"), "My File 2026")
    }

    /// End-to-end: rename a real staged file with a traversal payload as the
    /// new name and confirm the result never leaves the item's own staging
    /// subdirectory.
    func testRenameCannotEscapeTheStagingDirectory() throws {
        let itemID = UUID()
        let tmpSource = FileManager.default.temporaryDirectory.appendingPathComponent("traversal_test_\(itemID.uuidString).txt")
        try "hello".write(to: tmpSource, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmpSource) }

        guard let staged = ShelfStagingService.shared.stageFileSync(sourceURL: tmpSource, itemID: itemID) else {
            XCTFail("staging failed")
            return
        }
        let stagingSubdirectory = staged.deletingLastPathComponent()

        let renamed = ShelfStagingService.shared.rename(currentURL: staged, toBaseName: "../../../../tmp/evil")

        XCTAssertNotNil(renamed)
        XCTAssertEqual(renamed?.deletingLastPathComponent(), stagingSubdirectory, "rename must stay inside the item's own staging subdirectory")
        XCTAssertFalse(renamed?.path.contains("..") ?? true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamed?.path ?? ""))
        XCTAssertFalse(FileManager.default.fileExists(atPath: "/tmp/evil.txt"), "the traversal target must not have been created")

        ShelfStagingService.shared.removeStaged(itemID: itemID)
    }
}

/// The staging directory outlives the shelves that filled it — extra shelves
/// are session-only, and a shelf cleared mid-copy leaves a directory behind
/// that nothing would ever go back for.
@MainActor
final class ShelfStagingSweepTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("StagingSweepTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeItemDirectory(named name: String) throws -> URL {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("staged".utf8).write(to: directory.appendingPathComponent("file.txt"))
        return directory
    }

    func testSweepRemovesDirectoriesNoLiveItemClaims() throws {
        let live = UUID()
        let orphan = UUID()
        let liveDirectory = try makeItemDirectory(named: live.uuidString)
        let orphanDirectory = try makeItemDirectory(named: orphan.uuidString)

        let removed = ShelfStagingService.sweepOrphans(in: root, keepingItemIDs: [live])

        XCTAssertEqual(removed, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: liveDirectory.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanDirectory.path))
    }

    func testSweepLeavesAnythingNotNamedAfterAUUIDAlone() throws {
        // A staging root the user pointed somewhere of their own must not
        // have unrelated files swept out from under it.
        let unrelated = try makeItemDirectory(named: "My Documents")

        let removed = ShelfStagingService.sweepOrphans(in: root, keepingItemIDs: [])

        XCTAssertEqual(removed, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }
}
