@testable import UsageTray
import XCTest

final class MediaPriorityTests: XCTestCase {
    private let ytmApp = "com.google.Chrome.app.cinhimbnkkaeohfgghhklpknlkffjgod"

    private func track(_ title: String, from bundle: String, playing: Bool = true) -> NowPlaying {
        NowPlaying(bundleIdentifier: bundle, title: title, playbackRate: playing ? 1 : 0, isPlaying: playing)
    }

    // MARK: - Telling them apart

    func testTheYouTubeMusicWebAppIsYouTubeMusicInAnyChromiumBrowser() {
        XCTAssertEqual(MediaSource.classify(bundleIdentifier: ytmApp, hasYouTubeTab: false), .youtubeMusic)
        XCTAssertEqual(MediaSource.classify(bundleIdentifier: "com.brave.Browser.app.cinhimbnkkaeohfgghhklpknlkffjgod", hasYouTubeTab: true), .youtubeMusic)
    }

    func testABrowserWithAYouTubeTabIsYouTube() {
        XCTAssertEqual(MediaSource.classify(bundleIdentifier: "com.google.Chrome", hasYouTubeTab: true), .youtube)
        XCTAssertEqual(MediaSource.classify(bundleIdentifier: "com.google.Chrome", hasYouTubeTab: false), .app(bundleIdentifier: "com.google.Chrome"))
    }

    func testOtherAppsAreThemselves() {
        XCTAssertEqual(MediaSource.classify(bundleIdentifier: "com.spotify.client", hasYouTubeTab: true), .app(bundleIdentifier: "com.spotify.client"))
    }

    // MARK: - Priority

    func testWithoutYouTubeMusicTheSystemDecides() {
        let video = track("A video", from: "com.google.Chrome")
        let choice = MediaPriority.choose(system: video, youtubeMusic: nil, prefersYouTubeMusic: true, hasYouTubeTab: true)

        XCTAssertEqual(choice.nowPlaying, video)
        XCTAssertEqual(choice.source, .youtube)
        XCTAssertEqual(choice.controller, .system)
    }

    func testAPausedYouTubeMusicWinsOverAPlayingYouTubeVideo() {
        let video = track("A video", from: "com.google.Chrome", playing: true)
        let song = track("A song", from: ytmApp, playing: false)
        let choice = MediaPriority.choose(system: video, youtubeMusic: song, prefersYouTubeMusic: true, hasYouTubeTab: true)

        XCTAssertEqual(choice.nowPlaying?.title, "A song")
        XCTAssertEqual(choice.nowPlaying?.isPlaying, false, "shown paused, ready to continue")
        XCTAssertEqual(choice.source, .youtubeMusic)
        XCTAssertEqual(choice.controller, .youtubeMusicApp, "MediaRemote would reach the video instead")
    }

    func testWhenTheSystemIsReportingYouTubeMusicItsReportIsUsed() {
        var reported = track("A song", from: ytmApp)
        reported.artworkData = Data([1, 2, 3])
        let client = track("A song", from: ytmApp)
        let choice = MediaPriority.choose(system: reported, youtubeMusic: client, prefersYouTubeMusic: true, hasYouTubeTab: false)

        XCTAssertEqual(choice.nowPlaying?.artworkData, Data([1, 2, 3]))
        XCTAssertEqual(choice.source, .youtubeMusic)
        XCTAssertEqual(choice.controller, .system)
    }

    func testThePreferenceCanBeSwitchedOff() {
        let video = track("A video", from: "com.google.Chrome")
        let song = track("A song", from: ytmApp)
        let choice = MediaPriority.choose(system: video, youtubeMusic: song, prefersYouTubeMusic: false, hasYouTubeTab: true)

        XCTAssertEqual(choice.nowPlaying?.title, "A video")
        XCTAssertEqual(choice.controller, .system)
    }

    func testYouTubeMusicAloneIsShownEvenWithNothingElse() {
        let song = track("A song", from: ytmApp, playing: false)
        let choice = MediaPriority.choose(system: nil, youtubeMusic: song, prefersYouTubeMusic: true, hasYouTubeTab: false)

        XCTAssertEqual(choice.nowPlaying?.title, "A song")
        XCTAssertEqual(choice.controller, .youtubeMusicApp)
    }
}
