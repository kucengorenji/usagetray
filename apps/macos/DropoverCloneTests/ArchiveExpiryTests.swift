@testable import DropoverClone
import XCTest

/// Every "Compress to ZIP" and every whole-shelf drag-out writes an archive,
/// and nothing ever removed them — the directory only grew.
final class ArchiveExpiryTests: XCTestCase {
    private var archives: URL!

    override func setUpWithError() throws {
        archives = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DropoverClone/Archives", isDirectory: true)
        try FileManager.default.createDirectory(at: archives, withIntermediateDirectories: true)
    }

    private func makeArchive(named name: String, ageInDays: Double) throws -> URL {
        let url = archives.appendingPathComponent(name)
        try Data("zip".utf8).write(to: url)
        let modified = Date().addingTimeInterval(-ageInDays * 24 * 60 * 60)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        return url
    }

    func testRemovesArchivesPastTheMaxAge() throws {
        let old = try makeArchive(named: "ExpiryTest_old_\(UUID().uuidString).zip", ageInDays: 30)
        let recent = try makeArchive(named: "ExpiryTest_recent_\(UUID().uuidString).zip", ageInDays: 1)
        defer { try? FileManager.default.removeItem(at: recent) }

        InstantActionsService.removeExpiredArchives()

        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recent.path), "an archive the user may not have moved yet must survive")
    }

    func testLeavesNonArchivesAlone() throws {
        let url = archives.appendingPathComponent("ExpiryTest_notes_\(UUID().uuidString).txt")
        try Data("keep".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60 * 24 * 60 * 60)], ofItemAtPath: url.path)
        defer { try? FileManager.default.removeItem(at: url) }

        InstantActionsService.removeExpiredArchives()

        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
}
