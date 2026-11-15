@testable import UsageTray
import XCTest

/// Every "Compress to ZIP" and every whole-shelf drag-out writes an archive,
/// and nothing ever removed them — the directory only grew.
@MainActor
final class ArchiveExpiryTests: XCTestCase {
    private var archives: URL!

    /// A scratch directory, never the real Archives folder: sweeping that
    /// would delete archives the user hasn't moved yet.
    override func setUpWithError() throws {
        archives = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArchiveExpiryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: archives, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: archives)
    }

    private func makeArchive(named name: String, ageInDays: Double) throws -> URL {
        let url = archives.appendingPathComponent(name)
        try Data("zip".utf8).write(to: url)
        let modified = Date().addingTimeInterval(-ageInDays * 24 * 60 * 60)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        return url
    }

    func testRemovesArchivesPastTheMaxAge() throws {
        let old = try makeArchive(named: "old.zip", ageInDays: 30)
        let recent = try makeArchive(named: "recent.zip", ageInDays: 1)

        InstantActionsService.removeExpiredArchives(in: archives)

        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recent.path), "an archive the user may not have moved yet must survive")
    }

    func testLeavesNonArchivesAlone() throws {
        let url = archives.appendingPathComponent("notes.txt")
        try Data("keep".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60 * 24 * 60 * 60)], ofItemAtPath: url.path)

        InstantActionsService.removeExpiredArchives(in: archives)

        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
}
