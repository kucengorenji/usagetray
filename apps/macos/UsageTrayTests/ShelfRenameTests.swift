@testable import UsageTray
import XCTest

@MainActor
final class ShelfRenameTests: XCTestCase {
    func testRenamingTextItemOnlyChangesDisplayName() {
        let store = ShelfStore(persistence: nil)
        let item = ShelfItem(text: "original note")
        store.add(item)

        store.rename(item, to: "renamed note")

        XCTAssertEqual(store.items.first?.name, "renamed note")
    }

    func testRenamingFileItemRenamesStagedFileOnDisk() throws {
        let tmpSource = FileManager.default.temporaryDirectory.appendingPathComponent("rename_test_\(UUID().uuidString).txt")
        try "hello".write(to: tmpSource, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmpSource) }

        let store = ShelfStore(persistence: nil)
        let item = ShelfItem(url: tmpSource)
        store.add(item) // kicks off real async staging, same path the app uses

        // Wait for ShelfStore.stageFileAsync's background copy + main-queue
        // hop to actually land before renaming — rename() is a no-op until
        // stagedURL is set.
        let stagedExpectation = expectation(description: "file finishes staging")
        var stagedURLBeforeRename: URL?
        let pollTimer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { timer in
            if let url = store.items.first?.stagedURL {
                stagedURLBeforeRename = url
                timer.invalidate()
                stagedExpectation.fulfill()
            }
        }
        wait(for: [stagedExpectation], timeout: 2.0)
        pollTimer.invalidate()

        guard let stagedURLBeforeRename else {
            XCTFail("staging never completed")
            return
        }

        store.rename(item, to: "renamed")

        let updated = store.items.first
        XCTAssertEqual(updated?.name, "renamed.txt", "extension should be preserved when the new name omits one")
        XCTAssertTrue(FileManager.default.fileExists(atPath: updated?.stagedURL?.path ?? ""))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: stagedURLBeforeRename.path),
            "the pre-rename staged filename should no longer exist"
        )

        ShelfStagingService.shared.removeStaged(itemID: item.id)
    }
}

/// Adding an item that already has a staged copy.
///
/// Every restored item went through `add`, which staged it again from its
/// original source: the copy was redone at each launch, and a renamed item
/// was pointed back at a fresh copy under its old name.
@MainActor
final class ShelfRestageTests: XCTestCase {
    func testAnAlreadyStagedItemKeepsItsCopy() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("RestageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let source = scratch.appendingPathComponent("original.txt")
        try Data("source".utf8).write(to: source)
        let renamedCopy = scratch.appendingPathComponent("renamed.txt")
        try Data("source".utf8).write(to: renamedCopy)

        var item = ShelfItem(url: source)
        item.stagedURL = renamedCopy
        let store = ShelfStore(persistence: nil)
        defer { store.remove(item) }

        store.add(item)
        let settled = expectation(description: "any staging has finished")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
            DispatchQueue.main.async { settled.fulfill() }
        }
        wait(for: [settled], timeout: 2)

        XCTAssertEqual(store.items.first?.stagedURL, renamedCopy)
    }
}
