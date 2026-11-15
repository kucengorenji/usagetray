@testable import UsageTray
import XCTest

/// UsageTray offers to move itself into Applications only when it is running
/// from somewhere it shouldn't live.
@MainActor
final class InstallLocationTests: XCTestCase {
    private let home = "/Users/someone"

    func testRunningFromTheDiskImageOffersAMove() {
        XCTAssertTrue(InstallLocation.shouldOfferMove(appPath: "/Volumes/UsageTray 5.0/UsageTray.app", home: home))
    }

    func testAGatekeeperTranslocationOffersAMove() {
        XCTAssertTrue(InstallLocation.shouldOfferMove(appPath: "/private/var/folders/x/T/AppTranslocation/ABC/d/UsageTray.app", home: home))
    }

    func testDownloadsOffersAMove() {
        XCTAssertTrue(InstallLocation.shouldOfferMove(appPath: "/Users/someone/Downloads/UsageTray.app", home: home))
    }

    func testApplicationsAndBuildFoldersAreLeftAlone() {
        XCTAssertFalse(InstallLocation.shouldOfferMove(appPath: "/Applications/UsageTray.app", home: home))
        XCTAssertFalse(InstallLocation.shouldOfferMove(appPath: "/Users/someone/Applications/UsageTray.app", home: home))
        XCTAssertFalse(InstallLocation.shouldOfferMove(appPath: "/Users/someone/Developer/dropover-clone/build/UsageTray.app", home: home))
    }

    func testTheVolumeToEjectIsTheDiskImageRoot() {
        XCTAssertEqual(InstallLocation.volume(containing: "/Volumes/UsageTray 5.0/UsageTray.app"), "/Volumes/UsageTray 5.0")
        XCTAssertNil(InstallLocation.volume(containing: "/Applications/UsageTray.app"))
    }
}
