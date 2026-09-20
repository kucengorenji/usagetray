import AppKit
@testable import DropoverClone
import UniformTypeIdentifiers
import XCTest

/// Dropping a picture dragged out of a web page.
///
/// Measured from a real Chrome drag (an image tab on i.pinimg.com): it
/// carries `public.url`, the image's own `public.jpeg` bytes, *and* an empty
/// `com.apple.pasteboard.promised-file-url`. The loader took the file branch
/// on the strength of that last one, got nothing back, and dropped the item
/// — so an image dragged from a web page never reached the shelf at all,
/// while the pixels were right there in the drag.
final class WebImageDropTests: XCTestCase {
    private func jpegData() throws -> Data {
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            NSColor.systemPink.setFill()
            rect.fill()
            return true
        }
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        return try XCTUnwrap(rep.representation(using: .jpeg, properties: [:]))
    }

    private func loadOne(from provider: NSItemProvider) throws -> ShelfItem {
        var loaded: [ShelfItem] = []
        let done = expectation(description: "drop loaded")
        ShelfDropLoader.loadItems(from: [provider]) { items in
            loaded = items
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        let item = try XCTUnwrap(loaded.first, "the drop produced nothing")
        addTeardownBlock { ShelfStagingService.shared.removeStaged(itemID: item.id) }
        return item
    }

    /// The Chrome drag, reproduced: a promised file URL with nothing behind
    /// it, the link to the image, and the image itself.
    func testAWebImageLandsAsThePictureNotAsNothing() throws {
        let data = try jpegData()
        let provider = NSItemProvider()
        provider.suggestedName = "3d3154592b1fca7ab984f6a402c5731b.jpg"
        provider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { completion in
            completion(Data(), nil) // the promise, unfulfilled — exactly what Chrome offers
            return nil
        }
        provider.registerDataRepresentation(forTypeIdentifier: UTType.jpeg.identifier, visibility: .all) { completion in
            completion(data, nil)
            return nil
        }

        let item = try loadOne(from: provider)

        XCTAssertEqual(item.type, .image)
        XCTAssertEqual(item.name, "3d3154592b1fca7ab984f6a402c5731b.jpg")
        let staged = try XCTUnwrap(item.stagedURL)
        XCTAssertEqual(try Data(contentsOf: staged), data, "the original bytes are kept, not re-encoded")
    }

    /// A link with no picture behind it is still a link.
    func testAPlainWebLinkIsStillALink() throws {
        let provider = NSItemProvider(object: URL(string: "https://example.com/page")! as NSURL)

        let item = try loadOne(from: provider)

        XCTAssertEqual(item.type, .url)
        XCTAssertEqual(item.url?.absoluteString, "https://example.com/page")
    }

    /// And a real file still wins over everything else.
    func testAFileDragStillLandsAsAFile() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("WebImageDrop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: scratch) }
        let file = scratch.appendingPathComponent("photo.jpg")
        try jpegData().write(to: file)

        let item = try loadOne(from: NSItemProvider(object: file as NSURL))

        XCTAssertEqual(item.type, .file)
        XCTAssertEqual(item.name, "photo.jpg")
    }

    /// The clipboard route — right-click → Copy Image — through the same
    /// rules, since that is what the menu bar and notch targets read.
    func testACopiedWebImageLandsAsThePicture() throws {
        let data = try jpegData()
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("DropoverCloneTests-\(UUID().uuidString)"))
        addTeardownBlock { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        let entry = NSPasteboardItem()
        entry.setData(data, forType: .init(UTType.jpeg.identifier))
        entry.setString("https://i.pinimg.com/736x/photo.jpg", forType: .URL)
        pasteboard.writeObjects([entry])

        var loaded: [ShelfItem] = []
        let done = expectation(description: "clipboard read")
        ShelfDropLoader.loadItems(from: pasteboard) { items in
            loaded = items
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        let item = try XCTUnwrap(loaded.first)
        addTeardownBlock { ShelfStagingService.shared.removeStaged(itemID: item.id) }
        XCTAssertEqual(item.type, .image)
        XCTAssertEqual(item.name, "photo.jpg", "named after the image it came from, not Image Snippet")
    }

    func testTheStagedNameKeepsAMeaningfulExtension() {
        XCTAssertEqual(ShelfDropLoader.imageFileName(suggested: "cat.jpg", type: .jpeg), "cat.jpg")
        XCTAssertEqual(ShelfDropLoader.imageFileName(suggested: "cat", type: .png), "cat.png")
        XCTAssertEqual(ShelfDropLoader.imageFileName(suggested: nil, type: .jpeg), "Image.jpeg")
        XCTAssertEqual(ShelfDropLoader.imageFileName(suggested: "", type: .png), "Image.png")
    }
}
