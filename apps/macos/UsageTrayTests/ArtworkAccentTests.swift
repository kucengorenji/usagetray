@testable import UsageTray
import XCTest

final class ArtworkAccentTests: XCTestCase {
    private typealias RGB = ArtworkAccent.RGB

    func testTheColourCoveringMostOfThePictureWins() throws {
        let red = RGB(red: 0.9, green: 0.1, blue: 0.1)
        let blue = RGB(red: 0.1, green: 0.2, blue: 0.9)
        let accent = try XCTUnwrap(ArtworkAccent.accent(of: Array(repeating: red, count: 10) + Array(repeating: blue, count: 30)))

        XCTAssertGreaterThan(accent.blue, accent.red)
    }

    func testGreysAreIgnored() throws {
        let grey = RGB(red: 0.5, green: 0.5, blue: 0.5)
        let green = RGB(red: 0.1, green: 0.8, blue: 0.2)
        let accent = try XCTUnwrap(ArtworkAccent.accent(of: Array(repeating: grey, count: 100) + [green]))

        XCTAssertGreaterThan(accent.green, accent.red, "a mostly grey cover still takes its one colour")
    }

    func testAnAllGreyPictureHasNoAccent() {
        XCTAssertNil(ArtworkAccent.accent(of: Array(repeating: RGB(red: 0.3, green: 0.3, blue: 0.3), count: 50)))
    }

    func testADarkColourIsLiftedToReadOnBlack() {
        let navy = RGB(red: 0.05, green: 0.05, blue: 0.3)
        let lifted = ArtworkAccent.lifted(navy)

        XCTAssertEqual(ArtworkAccent.hsb(lifted).brightness, ArtworkAccent.minimumBrightness, accuracy: 0.01)
        XCTAssertEqual(ArtworkAccent.hsb(lifted).hue, ArtworkAccent.hsb(navy).hue, accuracy: 0.01, "the hue stays")
    }

    func testABrightColourIsLeftAlone() {
        let yellow = RGB(red: 1, green: 0.9, blue: 0.2)
        XCTAssertEqual(ArtworkAccent.lifted(yellow), yellow)
    }
}
