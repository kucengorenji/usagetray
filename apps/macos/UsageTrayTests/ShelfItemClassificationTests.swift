import AppKit
@testable import UsageTray
import XCTest

@MainActor
final class ShelfItemClassificationTests: XCTestCase {
    func testHTTPURLIsClassifiedAsURLType() {
        let item = ShelfItem(url: URL(string: "http://example.com")!)
        XCTAssertEqual(item.type, .url)
        XCTAssertEqual(item.name, "http://example.com")
    }

    func testHTTPSURLIsClassifiedAsURLType() {
        let item = ShelfItem(url: URL(string: "https://example.com/page?query=1")!)
        XCTAssertEqual(item.type, .url)
    }

    func testLocalFileURLIsClassifiedAsFileType() {
        let item = ShelfItem(url: URL(fileURLWithPath: "/tmp/report.pdf"))
        XCTAssertEqual(item.type, .file)
        XCTAssertEqual(item.name, "report.pdf")
    }

    func testLocalDirectoryURLIsAlsoClassifiedAsFileType() {
        // Folders are staged/zipped/dragged the same way regular files are —
        // there's no separate "folder" ShelfItemType.
        let item = ShelfItem(url: URL(fileURLWithPath: "/tmp/SomeFolder", isDirectory: true))
        XCTAssertEqual(item.type, .file)
        XCTAssertEqual(item.name, "SomeFolder")
    }

    func testShortTextIsNotTruncated() {
        let item = ShelfItem(text: "short note")
        XCTAssertEqual(item.name, "short note")
        XCTAssertEqual(item.type, .text)
    }

    func testLongTextIsTruncatedWithEllipsis() {
        let longText = String(repeating: "x", count: 50)
        let item = ShelfItem(text: longText)

        XCTAssertEqual(item.name, String(repeating: "x", count: 30) + "...")
    }

    func testImageItemIsClassifiedAsImageType() {
        let image = NSImage(size: NSSize(width: 2, height: 2))
        let item = ShelfItem(image: image, name: "Snippet")

        XCTAssertEqual(item.type, .image)
        XCTAssertEqual(item.name, "Snippet")

        ShelfStagingService.shared.removeStaged(itemID: item.id)
    }
}
