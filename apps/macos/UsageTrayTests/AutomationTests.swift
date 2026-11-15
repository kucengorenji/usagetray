@testable import UsageTray
import XCTest

/// Watched folders, custom actions and excluded apps.
@MainActor
final class AutomationTests: XCTestCase {
    // MARK: - Excluded apps

    func testAnExcludedAppIsExcludedAndOthersAreNot() {
        XCTAssertTrue(AppExclusions.isExcluded("com.figma.Desktop", in: ["com.figma.Desktop"]))
        XCTAssertFalse(AppExclusions.isExcluded("com.apple.finder", in: ["com.figma.Desktop"]))
        XCTAssertFalse(AppExclusions.isExcluded(nil, in: ["com.figma.Desktop"]))
    }

    // MARK: - Watched folders

    func testHiddenFilesAndUnfinishedDownloadsAreNotBroughtOver() {
        XCTAssertTrue(WatchedFolders.isCandidate("Screenshot 2026-09-25 at 21.31.28.png"))
        XCTAssertFalse(WatchedFolders.isCandidate(".Screenshot 2026-09-25 at 21.31.28.png"))
        XCTAssertFalse(WatchedFolders.isCandidate("movie.mp4.crdownload"))
        XCTAssertFalse(WatchedFolders.isCandidate("archive.zip.download"))
        XCTAssertFalse(WatchedFolders.isCandidate(".DS_Store"))
    }

    func testANewFileInAWatchedFolderIsHandedOverOnceItHasSettled() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Watched-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "already here".write(to: folder.appendingPathComponent("old.txt"), atomically: true, encoding: .utf8)

        let arrived = expectation(description: "the new file is handed over")
        var delivered: [String] = []
        let watcher = FolderWatcher(folder: folder) { files, _ in
            delivered += files.map(\.lastPathComponent)
            arrived.fulfill()
        }
        XCTAssertNotNil(watcher)

        try "new".write(to: folder.appendingPathComponent("new.txt"), atomically: false, encoding: .utf8)
        wait(for: [arrived], timeout: 5)

        XCTAssertEqual(delivered, ["new.txt"], "only what arrived, not what was already there")
        withExtendedLifetime(watcher) {}
    }

    // MARK: - Custom actions

    private func run(_ command: String, on paths: [String] = [], timeout: TimeInterval = 20) -> Result<String, CustomActions.Failure>? {
        var outcome: Result<String, CustomActions.Failure>?
        let done = expectation(description: "the command finishes")
        CustomActions.run(CustomAction(name: "Test", command: command), on: paths, timeout: timeout) { result in
            outcome = result
            done.fulfill()
        }
        wait(for: [done], timeout: timeout + 10)
        return outcome
    }

    func testTheFilesArriveAsArguments() {
        XCTAssertEqual(try run(#"echo "$# $1""#, on: ["/tmp/one file.png", "/tmp/two.png"])?.get(), "2 /tmp/one file.png")
    }

    func testTheFilesArriveInTheEnvironmentToo() {
        XCTAssertEqual(try run(#"echo "$DROPSINI_FILES" | tail -1"#, on: ["/tmp/a", "/tmp/b"])?.get(), "/tmp/b")
    }

    func testAFailingCommandSaysWhy() {
        XCTAssertEqual(run("echo 'no such thing' >&2; exit 3"), .failure(.exited(status: 3, message: "no such thing")))
    }

    func testACommandThatHangsIsStopped() {
        XCTAssertEqual(run("sleep 30", timeout: 1), .failure(.timedOut))
    }

    func testCustomActionsSurviveARelaunch() {
        let saved = CustomActions.all
        defer { CustomActions.all = saved }
        let action = CustomAction(name: "Optimise", command: "imageoptim \"$@\"")
        CustomActions.all = [action]
        XCTAssertEqual(CustomActions.all, [action])
    }
}
