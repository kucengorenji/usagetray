@testable import UsageTray
import XCTest

/// Dropsini offers to move itself into Applications only when it is running
/// from somewhere it shouldn't live.
@MainActor
final class InstallLocationTests: XCTestCase {
    private let home = "/Users/someone"

    func testRunningFromTheDiskImageOffersAMove() {
        XCTAssertTrue(InstallLocation.shouldOfferMove(appPath: "/Volumes/Dropsini 5.0/Dropsini.app", home: home))
    }

    func testAGatekeeperTranslocationOffersAMove() {
        XCTAssertTrue(InstallLocation.shouldOfferMove(appPath: "/private/var/folders/x/T/AppTranslocation/ABC/d/Dropsini.app", home: home))
    }

    func testDownloadsOffersAMove() {
        XCTAssertTrue(InstallLocation.shouldOfferMove(appPath: "/Users/someone/Downloads/Dropsini.app", home: home))
    }

    func testApplicationsAndBuildFoldersAreLeftAlone() {
        XCTAssertFalse(InstallLocation.shouldOfferMove(appPath: "/Applications/Dropsini.app", home: home))
        XCTAssertFalse(InstallLocation.shouldOfferMove(appPath: "/Users/someone/Applications/Dropsini.app", home: home))
        XCTAssertFalse(InstallLocation.shouldOfferMove(appPath: "/Users/someone/Developer/dropover-clone/build/Dropsini.app", home: home))
    }

    func testTheVolumeToEjectIsTheDiskImageRoot() {
        XCTAssertEqual(InstallLocation.volume(containing: "/Volumes/Dropsini 5.0/Dropsini.app"), "/Volumes/Dropsini 5.0")
        XCTAssertNil(InstallLocation.volume(containing: "/Applications/Dropsini.app"))
    }
}
