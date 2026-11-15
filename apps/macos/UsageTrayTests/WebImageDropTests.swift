import AppKit
@testable import UsageTray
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
@MainActor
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
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("UsageTrayTests-\(UUID().uuidString)"))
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

    /// A file that only exists once someone asks for it — a photo dragged
    /// out of Photos, a Mail attachment. It is not a file URL until then,
    /// which is why these used to land as nothing.
    func testAPromisedFileOfAnyTypeIsClaimedAndStaged() throws {
        let contents = Data("promised contents".utf8)
        let provider = NSItemProvider()
        provider.suggestedName = "attachment.pdf"
        provider.registerFileRepresentation(forTypeIdentifier: UTType.pdf.identifier, fileOptions: [], visibility: .all) { completion in
            let temporary = FileManager.default.temporaryDirectory
                .appendingPathComponent("promise-\(UUID().uuidString).pdf")
            try? contents.write(to: temporary)
            completion(temporary, false, nil)
            return nil
        }

        let item = try loadOne(from: provider)

        XCTAssertEqual(item.type, .file)
        XCTAssertEqual(item.name, "attachment.pdf")
        let staged = try XCTUnwrap(item.stagedURL)
        XCTAssertEqual(try Data(contentsOf: staged), contents, "the promise is claimed before the temporary file goes away")
    }

    func testTheStagedNameKeepsAMeaningfulExtension() {
        // A name the source gave is passed through untouched.
        XCTAssertEqual(ShelfDropLoader.imageFileName(suggested: "cat.jpg", type: .jpeg), "cat.jpg")
        XCTAssertEqual(ShelfDropLoader.imageFileName(suggested: "holiday photo.JPG", type: .jpeg), "holiday photo.JPG")
        XCTAssertEqual(ShelfDropLoader.imageFileName(suggested: "cat", type: .png), "cat.png")
    }

    /// Two pictures pasted with nothing to name them after used to both be
    /// `Image.png`, so a shelf of them read as the same file twice.
    func testUnnamedImagesDoNotAllShareOneName() {
        let first = ShelfDropLoader.imageFileName(suggested: nil, type: .png, date: Date(timeIntervalSince1970: 1_758_000_000))
        let second = ShelfDropLoader.imageFileName(suggested: "", type: .png, date: Date(timeIntervalSince1970: 1_758_000_061))

        XCTAssertNotEqual(first, second)
        XCTAssertTrue(first.hasPrefix("Image "), "still says what it is: \(first)")
        XCTAssertTrue(first.hasSuffix(".png"))
    }

    /// A copied web image often has no link on the pasteboard — only the
    /// fragment of HTML the browser copied with it, which still says where
    /// the picture came from.
    func testTheNameIsFoundInCopiedHTMLWhenThereIsNoLink() {
        let html = "<meta charset='utf-8'><img src=\"https://i.pinimg.com/736x/3d3154.jpg\" alt='pin'>"

        XCTAssertEqual(ShelfDropLoader.imageName(inHTML: html), "3d3154.jpg")
        XCTAssertNil(ShelfDropLoader.imageName(inHTML: "<img src='data:image/png;base64,iVBORw0KGgo='>"))
        XCTAssertNil(ShelfDropLoader.imageName(inHTML: "<p>no image here</p>"))
    }
}

/// Which of a pasteboard's image formats is taken, and what the file is
/// called afterwards.
@MainActor
final class ImageFormatChoiceTests: XCTestCase {
    /// A copied GIF is offered as both `com.compuserve.gif` and `public.tiff`,
    /// and macOS's TIFF is one flattened frame — so taking whichever came
    /// first produced a still picture in a file called `.gif`.
    func testTheSourcesOwnFormatWinsOverAFlattenedTIFF() throws {
        let gif = Data("GIF89a — pretend this animates".utf8)
        let tiff = try XCTUnwrap(NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
            NSColor.blue.setFill()
            rect.fill()
            return true
        }.tiffRepresentation)

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("UsageTrayTests-\(UUID().uuidString)"))
        addTeardownBlock { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        let entry = NSPasteboardItem()
        // TIFF first, as a browser offers it.
        entry.setData(tiff, forType: .tiff)
        entry.setData(gif, forType: .init(UTType.gif.identifier))
        entry.setString("https://example.com/anim.gif", forType: .URL)
        pasteboard.writeObjects([entry])

        var loaded: [ShelfItem] = []
        let done = expectation(description: "read")
        ShelfDropLoader.loadItems(from: pasteboard) { loaded = $0; done.fulfill() }
        wait(for: [done], timeout: 5)

        let item = try XCTUnwrap(loaded.first)
        addTeardownBlock { ShelfStagingService.shared.removeStaged(itemID: item.id) }
        XCTAssertEqual(item.name, "anim.gif")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(item.stagedURL)), gif, "the GIF itself, not a single frame of it")
    }

    func testANameThatAlreadySaysWhatTheBytesAreIsLeftAlone() {
        XCTAssertEqual(ShelfDropLoader.imageFileName(suggested: "photo.jpg", type: .jpeg), "photo.jpg")
        XCTAssertEqual(ShelfDropLoader.imageFileName(suggested: "photo.JPEG", type: .jpeg), "photo.JPEG")
        XCTAssertEqual(ShelfDropLoader.imageFileName(suggested: "anim.gif", type: .gif), "anim.gif")
    }

    /// The file is named after what is in it, not after what the link
    /// claimed, when the two disagree.
    func testANameThatDisagreesWithTheBytesIsCorrected() {
        XCTAssertEqual(ShelfDropLoader.imageFileName(suggested: "anim.gif", type: .tiff), "anim.tiff")
    }
}

/// Two different files that both arrived as promises.
@MainActor
final class PromisedFileDedupTests: XCTestCase {
    private func promisedItem(named name: String, contents: String) throws -> ShelfItem {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("PromiseDedup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: scratch) }
        let file = scratch.appendingPathComponent(name)
        try Data(contents.utf8).write(to: file)
        let item = try XCTUnwrap(ShelfItem(promisedFileAt: file))
        addTeardownBlock { ShelfStagingService.shared.removeStaged(itemID: item.id) }
        return item
    }

    /// A promised file has no source URL, and comparing nil to nil made the
    /// *second* web image dropped on a shelf a duplicate of the first — so
    /// it silently never landed.
    func testTwoDifferentPromisedFilesBothLand() throws {
        let store = ShelfStore(persistence: nil)

        try store.add(promisedItem(named: "first.gif", contents: "one"))
        try store.add(promisedItem(named: "second.gif", contents: "two"))

        XCTAssertEqual(store.items.count, 2)
    }

    func testDroppingTheSameThingTwiceStillCountsOnce() throws {
        let store = ShelfStore(persistence: nil)

        try store.add(promisedItem(named: "same.gif", contents: "identical"))
        try store.add(promisedItem(named: "same.gif", contents: "identical"))

        XCTAssertEqual(store.items.count, 1)
    }
}
