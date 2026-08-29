@testable import DropoverClone
import XCTest

/// The URL scheme a script or launcher can use to reach a shelf.
final class ExternalRequestTests: XCTestCase {
    private func action(_ string: String) -> ExternalRequest.Action? {
        guard let url = URL(string: string) else { return nil }
        return ExternalRequest.Action.from(url)
    }

    func testEachActionIsRecognised() {
        XCTAssertEqual(action("dropoverclone://clipboard"), .clipboard)
        XCTAssertEqual(action("dropoverclone://shelf"), .shelf)
        XCTAssertEqual(action("dropoverclone://reopen"), .reopen)
    }

    /// People and scripts write both forms, so both work.
    func testTheSlashesDoNotMatter() {
        XCTAssertEqual(action("dropoverclone:///clipboard"), .clipboard)
        XCTAssertEqual(action("dropoverclone://Clipboard"), .clipboard)
    }

    func testAnotherAppsSchemeIsIgnored() {
        XCTAssertNil(action("dropover://clipboard"), "the real Dropover's scheme is not ours to answer")
        XCTAssertNil(action("https://example.com/clipboard"))
    }

    func testAnUnknownActionIsRejectedRatherThanGuessed() {
        XCTAssertNil(action("dropoverclone://delete-everything"))
        XCTAssertNil(action("dropoverclone://"))
    }
}
