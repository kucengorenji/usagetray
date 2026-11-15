import AppKit
@testable import UsageTray
import XCTest

/// The Paste Clipboard button goes idle when there is nothing to paste, and
/// a toast only ever takes down itself.
@MainActor
final class ShelfPasteTests: XCTestCase {
    private var pasteboard: NSPasteboard!

    override func setUp() {
        super.setUp()
        pasteboard = NSPasteboard(name: NSPasteboard.Name("ShelfPasteTests-\(UUID().uuidString)"))
        pasteboard.clearContents()
    }

    override func tearDown() {
        pasteboard.releaseGlobally()
        super.tearDown()
    }

    func testAnEmptyClipboardHasNothingToPaste() {
        XCTAssertFalse(ShelfPaste.isAvailable(on: pasteboard))
    }

    func testTextCanBePasted() {
        pasteboard.setString("hello", forType: .string)
        XCTAssertTrue(ShelfPaste.isAvailable(on: pasteboard))
    }

    func testAFileCanBePasted() {
        pasteboard.writeObjects([URL(fileURLWithPath: "/tmp/a.txt") as NSURL])
        XCTAssertTrue(ShelfPaste.isAvailable(on: pasteboard))
    }

    func testAPictureCanBePasted() {
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.lockFocus()
        NSColor.red.drawSwatch(in: NSRect(x: 0, y: 0, width: 4, height: 4))
        image.unlockFocus()
        pasteboard.writeObjects([image])
        XCTAssertTrue(ShelfPaste.isAvailable(on: pasteboard))
    }

    func testAddingSomethingAlreadyOnTheShelfSaysSo() {
        let store = ShelfStore(persistence: nil)
        let link = ShelfItem(url: URL(string: "https://example.com")!)

        XCTAssertTrue(store.add(link))
        XCTAssertFalse(store.add(ShelfItem(url: URL(string: "https://example.com")!)))
    }

    /// Each toast used to clear whatever was showing when its own timer ran
    /// out, so a second message inside three seconds vanished with the first.
    func testAnOldToastsTimerLeavesANewerToastAlone() {
        let shelf = ManagedShelf(name: "Test", store: ShelfStore(persistence: nil))
        shelf.showStatus("first")
        let expectation = expectation(description: "first timer fired")

        DispatchQueue.main.asyncAfter(deadline: .now() + ShelfStatus.duration - 1) {
            shelf.showStatus("second", kind: .failure)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + ShelfStatus.duration + 0.3) {
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: ShelfStatus.duration + 2)

        XCTAssertEqual(shelf.status?.message, "second")
        XCTAssertEqual(shelf.status?.kind, .failure)
    }
}
