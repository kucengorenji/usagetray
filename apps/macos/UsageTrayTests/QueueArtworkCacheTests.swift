import AppKit
@testable import UsageTray
import XCTest

@MainActor
final class QueueArtworkCacheTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("QueueArtworkCacheTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testASongKeepsItsPictureWhenThePageHasNotLoadedItYet() {
        let cache = QueueArtworkCache(directory: directory)
        let url = URL(string: "https://i.ytimg.com/vi/a/hqdefault.jpg")!
        _ = cache.fillIn([item("Hopes", "Olexandr Ignatov", url)])

        let filled = cache.fillIn([item("Hopes", "Olexandr Ignatov", nil), item("Other", "Someone", nil)])

        XCTAssertEqual(filled[0].thumbnail, url)
        XCTAssertNil(filled[1].thumbnail)
    }

    func testRememberedPicturesSurviveARelaunch() {
        let url = URL(string: "https://i.ytimg.com/vi/b/hqdefault.jpg")!
        _ = QueueArtworkCache(directory: directory).fillIn([item("Winter", "Vivaldi", url)])

        let relaunched = QueueArtworkCache(directory: directory)

        XCTAssertEqual(relaunched.fillIn([item("Winter", "Vivaldi", nil)])[0].thumbnail, url)
    }

    func testPicturesAreShrunkToTheRowsSize() throws {
        let big = NSImage(size: NSSize(width: 480, height: 360), flipped: false) { rect in
            NSColor.systemRed.setFill()
            rect.fill()
            return true
        }
        let tiff = try XCTUnwrap(big.tiffRepresentation)
        let small = try XCTUnwrap(QueueArtworkCache.shrink(tiff))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: small))
        XCTAssertEqual(max(rep.pixelsWide, rep.pixelsHigh), QueueArtworkCache.pixelSize)
    }

    func testOnlyWebPicturesAreFetched() async {
        let cache = QueueArtworkCache(directory: directory)
        let image = await cache.image(for: URL(string: "data:image/gif;base64,R0lGODlhAQABAAAAACw=")!)
        XCTAssertNil(image)
    }

    private func item(_ title: String, _ artist: String, _ url: URL?) -> QueueItem {
        QueueItem(index: 0, title: title, artist: artist, duration: "", thumbnail: url, isCurrent: false)
    }
}
