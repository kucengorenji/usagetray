import AppKit
@testable import UsageTray
import XCTest

/// The per-kind actions: what you can do to text, and what you can do to an
/// image. Grouped the way Dropover groups them rather than one flat list.
@MainActor
final class ItemActionTests: XCTestCase {
    // MARK: - Plain text

    /// The fix for pasting something copied out of a web page and getting
    /// its invisible passengers too.
    func testPlainTextStripsWhatSurvivesACopy() {
        let messy = ShelfItem(text: "hello\u{00A0}there\u{200B}\r\nsecond line  ")

        XCTAssertEqual(InstantActionsService.plainText(from: messy), "hello there\nsecond line")
    }

    func testPlainTextLeavesOrdinaryTextAlone() {
        XCTAssertEqual(InstantActionsService.plainText(from: ShelfItem(text: "just words")), "just words")
    }

    func testOnlyTextItemsHavePlainText() {
        XCTAssertNil(InstantActionsService.plainText(from: ShelfItem(url: URL(fileURLWithPath: "/tmp/a.png"))))
    }

    // MARK: - Image conversion

    private func makeImageItem(named name: String, in directory: URL) throws -> ShelfItem {
        let image = NSImage(size: NSSize(width: 8, height: 8))
        image.lockFocus()
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: 8, height: 8).fill()
        image.unlockFocus()

        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return ShelfItem(url: url)
    }

    func testConvertingWritesTheNewFormatBesideTheOriginal() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("ItemActions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let item = try makeImageItem(named: "shot.png", in: scratch)
        let converted = try XCTUnwrap(InstantActionsService.convert(item, to: .jpeg))

        XCTAssertEqual(converted.pathExtension, "jpeg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: converted.path))
    }

    /// A conversion that destroys the thing it converted is a trap.
    func testConvertingLeavesTheOriginalWhereItWas() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("ItemActions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let item = try makeImageItem(named: "shot.png", in: scratch)
        _ = InstantActionsService.convert(item, to: .jpeg)

        XCTAssertTrue(FileManager.default.fileExists(atPath: item.resolvedURL!.path))
    }

    /// Converting a PNG to PNG would write over the original, which is the
    /// one thing the rule above rules out.
    func testConvertingToTheFormatItAlreadyIsDoesNothing() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("ItemActions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let item = try makeImageItem(named: "shot.png", in: scratch)
        let result = InstantActionsService.convert(item, to: .png)

        XCTAssertEqual(result, item.resolvedURL)
    }

    func testConvertingSomethingThatIsNotAnImageFails() {
        let text = ShelfItem(text: "not an image")

        XCTAssertNil(InstantActionsService.convert(text, to: .png))
    }

    func testEveryFormatHasItsOwnNameAndExtension() {
        let formats = InstantActionsService.ImageFormat.allCases
        XCTAssertEqual(Set(formats.map(\.displayName)).count, formats.count)
        XCTAssertEqual(Set(formats.map(\.fileExtension)).count, formats.count)
    }
}
