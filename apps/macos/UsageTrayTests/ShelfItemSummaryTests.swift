@testable import UsageTray
import XCTest

/// The wording the detail header and the collapsed pill use ("11 Images",
/// "Selected: 3 Images · 22,3 MB"). Pure functions, so the rules are checked
/// here rather than by squinting at a running shelf.
@MainActor
final class ShelfItemSummaryTests: XCTestCase {
    private func link(_ address: String) -> ShelfItem {
        ShelfItem(url: URL(string: address)!)
    }

    private func file(_ name: String) -> ShelfItem {
        ShelfItem(url: URL(fileURLWithPath: "/tmp/\(name)"))
    }

    func testEmptyShelf() {
        XCTAssertEqual(ShelfItemSummary.title(for: []), "Empty")
    }

    func testSingleItemUsesTheSingularNoun() {
        XCTAssertEqual(ShelfItemSummary.title(for: [file("report.pdf")]), "1 Document")
    }

    func testHomogeneousItemsGetTheirOwnNoun() {
        XCTAssertEqual(ShelfItemSummary.title(for: [file("a.pdf"), file("b.pdf")]), "2 Documents")
        XCTAssertEqual(ShelfItemSummary.title(for: [link("https://example.com"), link("https://example.org")]), "2 Links")
        XCTAssertEqual(ShelfItemSummary.title(for: [ShelfItem(text: "hello")]), "1 Snippet")
    }

    func testMixedItemsFallBackToTheGenericNoun() {
        // "3 Documents" would simply be wrong here.
        let items = [file("a.pdf"), link("https://example.com"), ShelfItem(text: "note")]
        XCTAssertEqual(ShelfItemSummary.title(for: items), "3 Items")
    }

    func testSubtitleDescribesTheSelectionWhenThereIsOne() {
        let items = [file("a.pdf"), file("b.pdf"), file("c.pdf")]
        let subtitle = ShelfItemSummary.subtitle(for: items, selectedIDs: [items[0].id, items[1].id])

        XCTAssertTrue(subtitle.hasPrefix("Selected: 2 Documents"), "got \(subtitle)")
    }

    func testSubtitleWithoutASelectionDoesNotMentionSelection() {
        let items = [file("a.pdf"), file("b.pdf")]
        let subtitle = ShelfItemSummary.subtitle(for: items, selectedIDs: [])

        XCTAssertFalse(subtitle.contains("Selected"), "got \(subtitle)")
    }

    func testSizesAreSummedAcrossItems() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        var items: [ShelfItem] = []
        for (index, byteCount) in [1000, 2000].enumerated() {
            let url = directory.appendingPathComponent("file\(index).bin")
            try Data(repeating: 0, count: byteCount).write(to: url)
            items.append(ShelfItem(url: url))
        }

        XCTAssertEqual(ShelfItemSummary.totalSize(of: items), 3000)
    }

    func testItemsWithNoFileBehindThemContributeNoSize() {
        // A text snippet or a link has no size on disk; it must not be
        // counted as zero *bytes on a missing path* either — it just doesn't
        // participate.
        XCTAssertEqual(ShelfItemSummary.totalSize(of: [ShelfItem(text: "hello"), link("https://example.com")]), 0)
        XCTAssertEqual(ShelfItemSummary.sizeDescription(of: [ShelfItem(text: "hello")]), "")
    }
}

/// A folder's size is what it holds, not its directory entry — which is a few
/// kilobytes whatever is inside, so a folder of large files read as tiny.
@MainActor
final class FolderSizeTests: XCTestCase {
    func testAFolderIsSizedByItsContents() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("FolderSizeTests-\(UUID().uuidString)", isDirectory: true)
        let nested = folder.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        try Data(count: 10000).write(to: folder.appendingPathComponent("a.bin"))
        try Data(count: 25000).write(to: nested.appendingPathComponent("b.bin"))

        XCTAssertEqual(ShelfItem(url: folder).sizeInBytes, 35000)
    }

    func testAFileIsSizedByItself() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("FolderSizeTests-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(count: 1234).write(to: file)

        XCTAssertEqual(ShelfItem(url: file).sizeInBytes, 1234)
    }
}

/// "159 KB • 735×1105" under a picture, only the size under anything else.
@MainActor
final class ShelfItemDetailTests: XCTestCase {
    func testAPictureShowsItsDimensionsAfterItsSize() {
        XCTAssertEqual(
            ShelfItemSummary.detail(size: "159 KB", dimensions: CGSize(width: 735, height: 1105)),
            "159 KB • 735×1105"
        )
    }

    func testAnythingElseShowsOnlyItsSize() {
        XCTAssertEqual(ShelfItemSummary.detail(size: "2 KB", dimensions: nil), "2 KB")
    }

    func testDimensionsAreReadFromTheFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dims-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 30, pixelsHigh: 20, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)

        XCTAssertEqual(ImageDimensions.pixelSize(at: url), CGSize(width: 30, height: 20))
    }

    func testANonImageHasNoDimensions() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dims-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try "not a picture".write(to: url, atomically: true, encoding: .utf8)

        XCTAssertNil(ImageDimensions.pixelSize(at: url))
    }
}
