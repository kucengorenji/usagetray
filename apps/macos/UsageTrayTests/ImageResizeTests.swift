import AppKit
@testable import UsageTray
import XCTest

/// A smaller copy of a picture, never a larger one, and never in place of
/// the original.
@MainActor
final class ImageResizeTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ImageResizeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func picture(width: Int, height: Int, named name: String = "photo.png") throws -> ShelfItem {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        let url = directory.appendingPathComponent(name)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        return ShelfItem(url: url)
    }

    func testHalfSizeHalvesTheLongestSide() {
        XCTAssertEqual(ImageResize.scale(0.5).targetLongestSide(for: CGSize(width: 800, height: 600)), 400)
    }

    func testAResizeNeverEnlarges() {
        XCTAssertNil(ImageResize.longestSide(2048).targetLongestSide(for: CGSize(width: 800, height: 600)))
    }

    func testTheCopyKeepsItsProportionsAndTheOriginalIsUntouched() throws {
        let item = try picture(width: 400, height: 200)
        let original = try Data(contentsOf: XCTUnwrap(item.resolvedURL))

        let resized = try ImageEditing.resize(item, to: .scale(0.5)).get()

        XCTAssertEqual(resized.lastPathComponent, "photo (50%).png")
        XCTAssertEqual(ImageDimensions.pixelSize(at: resized), CGSize(width: 200, height: 100))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(item.resolvedURL)), original)
    }

    func testAskingForMoreThanThePictureHasIsRefused() throws {
        let item = try picture(width: 300, height: 300)
        guard case .failure(.alreadySmaller) = ImageEditing.resize(item, to: .longestSide(1024)) else {
            return XCTFail("a 300px picture can't be resized to 1024px")
        }
    }
}
