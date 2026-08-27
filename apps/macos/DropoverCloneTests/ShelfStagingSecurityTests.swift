@testable import DropoverClone
import XCTest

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
