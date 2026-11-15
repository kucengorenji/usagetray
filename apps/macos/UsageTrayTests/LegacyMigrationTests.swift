@testable import UsageTray
import XCTest

/// Shelves and settings kept under the app's old name survive the rename.
@MainActor
final class LegacyMigrationTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("LegacyMigrationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: scratch)
        super.tearDown()
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func testTheOldFolderMovesToTheNewName() throws {
        let old = scratch.appendingPathComponent("DropoverClone", isDirectory: true)
        let new = scratch.appendingPathComponent("Dropsini", isDirectory: true)
        try write("[]", to: old.appendingPathComponent("shelves.json"))

        XCTAssertTrue(LegacyMigration.migrateFolder(from: old, to: new))
        XCTAssertTrue(FileManager.default.fileExists(atPath: new.appendingPathComponent("shelves.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
    }

    /// Something may have made the new folder first — an empty Staging
    /// directory is enough. The old contents merge in; nothing is overwritten.
    func testAnExistingNewFolderIsMergedIntoNotReplaced() throws {
        let old = scratch.appendingPathComponent("DropoverClone", isDirectory: true)
        let new = scratch.appendingPathComponent("Dropsini", isDirectory: true)
        try write("old shelves", to: old.appendingPathComponent("shelves.json"))
        try write("a staged file", to: old.appendingPathComponent("Staging/ID/photo.png"))
        try write("newer", to: new.appendingPathComponent("Archives/keep.zip"))
        try FileManager.default.createDirectory(at: new.appendingPathComponent("Staging"), withIntermediateDirectories: true)

        LegacyMigration.migrateFolder(from: old, to: new)

        XCTAssertEqual(try String(contentsOf: new.appendingPathComponent("shelves.json")), "old shelves")
        XCTAssertEqual(try String(contentsOf: new.appendingPathComponent("Staging/ID/photo.png")), "a staged file")
        XCTAssertEqual(try String(contentsOf: new.appendingPathComponent("Archives/keep.zip")), "newer")
    }

    func testNothingToMoveIsNotAMove() {
        XCTAssertFalse(LegacyMigration.migrateFolder(
            from: scratch.appendingPathComponent("missing"),
            to: scratch.appendingPathComponent("Dropsini")
        ))
    }

    /// Staged files are referenced by absolute URL, exactly as JSONEncoder
    /// writes one — escaped slashes, percent-encoded spaces.
    func testStagedPathsInTheShelvesFileFollowTheMove() throws {
        struct Stored: Codable { let stagedURL: URL }
        let support = scratch.appendingPathComponent("Application Support", isDirectory: true)
        let old = support.appendingPathComponent("DropoverClone", isDirectory: true)
        let new = support.appendingPathComponent("Dropsini", isDirectory: true)
        let staged = old.appendingPathComponent("Staging/ID/holiday photo.png")
        let file = new.appendingPathComponent("shelves.json")
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        try JSONEncoder().encode([Stored(stagedURL: staged)]).write(to: file)

        LegacyMigration.rewritePaths(in: file, moves: [(old, new)])

        let decoded = try JSONDecoder().decode([Stored].self, from: Data(contentsOf: file))
        XCTAssertEqual(decoded.first?.stagedURL.path, new.appendingPathComponent("Staging/ID/holiday photo.png").path)
    }

    func testSettingsCarryOverOnceWithoutOverwritingNewerOnes() {
        let defaults = UserDefaults.standard
        let legacy = "LegacyMigrationTests.old.\(UUID().uuidString)"
        let domain = "LegacyMigrationTests.new.\(UUID().uuidString)"
        defer {
            defaults.removePersistentDomain(forName: legacy)
            defaults.removePersistentDomain(forName: domain)
        }
        defaults.setPersistentDomain(["shakeEnabled": false, "hotkeyKeyCode": 49], forName: legacy)
        defaults.setPersistentDomain(["hotkeyKeyCode": 12], forName: domain)

        LegacyMigration.migrateDefaults(from: legacy, to: domain, defaults: defaults)

        let migrated = defaults.persistentDomain(forName: domain) ?? [:]
        XCTAssertEqual(migrated["shakeEnabled"] as? Bool, false)
        XCTAssertEqual(migrated["hotkeyKeyCode"] as? Int, 12, "a setting already made under the new name wins")

        // A later change under the new name survives the next launch.
        var changed = migrated
        changed["shakeEnabled"] = true
        defaults.setPersistentDomain(changed, forName: domain)
        LegacyMigration.migrateDefaults(from: legacy, to: domain, defaults: defaults)
        XCTAssertEqual(defaults.persistentDomain(forName: domain)?["shakeEnabled"] as? Bool, true)
    }

    /// Dropsini's settings win over DropoverClone's; DropoverClone's fill
    /// only what Dropsini never had. An old domain's own migration flags are
    /// not carried along as if they were settings.
    func testTheNewestEarlierNameWinsAndOlderOnesOnlyFillGaps() {
        let defaults = UserDefaults.standard
        let newest = "LegacyMigrationTests.dropsini.\(UUID().uuidString)"
        let oldest = "LegacyMigrationTests.dropover.\(UUID().uuidString)"
        let domain = "LegacyMigrationTests.usagetray.\(UUID().uuidString)"
        defer {
            for name in [newest, oldest, domain] {
                defaults.removePersistentDomain(forName: name)
            }
        }
        defaults.setPersistentDomain(["hotkeyKeyCode": 12, "migratedFromLegacyDefaults": true], forName: newest)
        defaults.setPersistentDomain(["hotkeyKeyCode": 49, "shakeEnabled": false], forName: oldest)

        for legacy in [newest, oldest] {
            LegacyMigration.migrateDefaults(from: legacy, to: domain, defaults: defaults)
        }

        let migrated = defaults.persistentDomain(forName: domain) ?? [:]
        XCTAssertEqual(migrated["hotkeyKeyCode"] as? Int, 12)
        XCTAssertEqual(migrated["shakeEnabled"] as? Bool, false)
        XCTAssertNil(migrated["migratedFromLegacyDefaults"])
        XCTAssertEqual(migrated["migratedDefaults.\(newest)"] as? Bool, true)
    }

    func testGenerationsAreNewestFirstAndEndBeforeThisApp() {
        XCTAssertEqual(LegacyMigration.generations.map(\.folderName), ["Dropsini", "DropoverClone"])
        XCTAssertFalse(LegacyMigration.generations.contains { $0.folderName == AppIdentity.name })
        XCTAssertTrue(LegacyMigration.pathFiles.contains("tray.json"))
    }

    /// An empty shelves file in the new folder, as a launch or a test run
    /// leaves it, must not keep the real one from moving in.
    func testAnEmptyNewFileGivesWayToAnOldOneWithItems() throws {
        let old = scratch.appendingPathComponent("Dropsini", isDirectory: true)
        let new = scratch.appendingPathComponent("UsageTray", isDirectory: true)
        try write(#"[{"id":"A","items":[{"id":"1"},{"id":"2"}]}]"#, to: old.appendingPathComponent("shelves.json"))
        try write("[]", to: new.appendingPathComponent("shelves.json"))
        try write("[]", to: new.appendingPathComponent("tray.json"))

        LegacyMigration.discardEmptyFiles(in: new, replacedBy: old)
        LegacyMigration.migrateFolder(from: old, to: new)

        XCTAssertEqual(LegacyMigration.itemCount(in: new.appendingPathComponent("shelves.json")), 2)
        XCTAssertEqual(LegacyMigration.itemCount(in: new.appendingPathComponent("tray.json")), 0, "nothing older to replace it with")
    }

    func testANewFileWithItemsIsNeverReplaced() throws {
        let old = scratch.appendingPathComponent("Dropsini", isDirectory: true)
        let new = scratch.appendingPathComponent("UsageTray", isDirectory: true)
        try write(#"[{"id":"1"}]"#, to: old.appendingPathComponent("tray.json"))
        try write(#"[{"id":"2"},{"id":"3"}]"#, to: new.appendingPathComponent("tray.json"))

        LegacyMigration.discardEmptyFiles(in: new, replacedBy: old)

        XCTAssertEqual(LegacyMigration.itemCount(in: new.appendingPathComponent("tray.json")), 2)
    }

    func testAnUnreadableFileIsNotEmpty() throws {
        let file = scratch.appendingPathComponent("shelves.json")
        try write("not json", to: file)
        XCTAssertNil(LegacyMigration.itemCount(in: file))
    }

    func testTheTestHostNeverUsesTheRealSupportFolder() {
        XCTAssertTrue(AppIdentity.isTestHost)
        XCTAssertFalse(AppIdentity.supportFolder.path.contains("Library/Application Support"))
    }
}
