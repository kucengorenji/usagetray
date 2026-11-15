@testable import UsageTray
import XCTest

/// The URL scheme a script or launcher can use to reach a shelf.
@MainActor
final class ExternalRequestTests: XCTestCase {
    private func action(_ string: String) -> ExternalRequest.Action? {
        guard let url = URL(string: string) else { return nil }
        return ExternalRequest.Action.from(url)
    }

    func testEachActionIsRecognised() {
        XCTAssertEqual(action("dropsini://clipboard"), .clipboard)
        XCTAssertEqual(action("dropsini://shelf"), .shelf)
        XCTAssertEqual(action("dropsini://reopen"), .reopen)
    }

    /// People and scripts write both forms, so both work.
    func testTheSlashesDoNotMatter() {
        XCTAssertEqual(action("dropsini:///clipboard"), .clipboard)
        XCTAssertEqual(action("dropsini://Clipboard"), .clipboard)
    }

    func testAnotherAppsSchemeIsIgnored() {
        XCTAssertNil(action("dropover://clipboard"), "the real Dropover's scheme is not ours to answer")
        XCTAssertNil(action("https://example.com/clipboard"))
    }

    func testAnUnknownActionIsRejectedRatherThanGuessed() {
        XCTAssertNil(action("dropsini://delete-everything"))
        XCTAssertNil(action("https://clipboard"))
        XCTAssertNil(action("dropsini://"))
    }

    /// Shortcuts and scripts written before the rename still work.
    func testTheSchemeFromBeforeTheRenameStillWorks() {
        XCTAssertEqual(action("dropoverclone://clipboard"), .clipboard)
    }

    func testNotchRouteOpensATab() {
        XCTAssertEqual(route("usagetray://notch/usage"), ExternalRequest.NotchRoute(tab: .usage))
        XCTAssertEqual(route("dropsini://notch/usage"), ExternalRequest.NotchRoute(tab: .usage), "the old scheme still works")
        XCTAssertEqual(route("dropsini:///notch/Music"), ExternalRequest.NotchRoute(tab: .music))
        XCTAssertEqual(route("dropsini://notch"), ExternalRequest.NotchRoute(tab: nil))
    }

    func testNotchRouteRejectsAnythingElse() {
        XCTAssertNil(route("dropsini://notch/calendar"))
        XCTAssertNil(route("dropsini://notch/usage/extra"))
        XCTAssertNil(route("dropsini://shelf"))
        XCTAssertNil(route("https://notch/usage"))
    }

    private func route(_ string: String) -> ExternalRequest.NotchRoute? {
        URL(string: string).flatMap(ExternalRequest.NotchRoute.from)
    }

    func testTheNewSchemeAndTheOldOnesAllWork() {
        for scheme in ["usagetray", "dropsini", "dropoverclone"] {
            XCTAssertEqual(action("\(scheme)://shelf"), .shelf, scheme)
        }
    }
}

/// The shelf's Settings… item and every Shortcuts action reach the app
/// through `AppDelegate.shared`. `NSApp.delegate as? AppDelegate` — what
/// they used — is always nil under SwiftUI's delegate adaptor.
@MainActor
final class AppDelegateReachTests: XCTestCase {
    @MainActor
    func testTheAppDelegateCanBeReached() {
        XCTAssertNotNil(AppDelegate.shared)
        XCTAssertNotNil(ShelfIntentBridge.delegate)
    }
}
