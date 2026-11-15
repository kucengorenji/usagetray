@testable import Dropsini
import XCTest

final class YouTubeMusicTabTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1000)

    func testAPlayingTrackIsRead() throws {
        let json = #"{"title":"Nannmonee","artist":"Some Artist","album":"An Album","artwork":"https://x/a.jpg","artworkData":null,"time":71.5,"duration":200,"paused":false}"#
        let reading = try XCTUnwrap(YouTubeMusicTab.parse(json, browser: "com.google.Chrome", capturedAt: now))
        let playing = try XCTUnwrap(reading.nowPlaying)

        XCTAssertEqual(playing.title, "Nannmonee")
        XCTAssertEqual(playing.artist, "Some Artist")
        XCTAssertEqual(playing.duration, 200)
        XCTAssertEqual(playing.elapsedTime, 71.5)
        XCTAssertTrue(playing.isPlaying)
        XCTAssertEqual(playing.elapsed(at: Date(timeIntervalSince1970: 1010)), 81.5, "advances from the moment it was read")
        XCTAssertEqual(playing.bundleIdentifier, "com.google.Chrome.app.cinhimbnkkaeohfgghhklpknlkffjgod")
        XCTAssertEqual(MediaSource.classify(bundleIdentifier: playing.bundleIdentifier, hasYouTubeTab: true), .youtubeMusic)
        XCTAssertEqual(reading.artworkURL, "https://x/a.jpg")
    }

    func testAPausedPlayerHoldsItsPlace() throws {
        let json = #"{"title":"T","artist":"","album":"","artwork":"","time":10,"duration":0,"paused":true}"#
        let playing = try XCTUnwrap(YouTubeMusicTab.parse(json, browser: "com.google.Chrome", capturedAt: now)?.nowPlaying)

        XCTAssertFalse(playing.isPlaying)
        XCTAssertNil(playing.artist, "empty strings are absent")
        XCTAssertNil(playing.duration, "an unknown length isn't zero")
        XCTAssertEqual(playing.elapsed(at: Date(timeIntervalSince1970: 1100)), 10)
    }

    func testAnOpenTabWithNothingQueuedIsNoTrack() throws {
        let reading = try XCTUnwrap(YouTubeMusicTab.parse(#"{"title":"","paused":true}"#, browser: "com.google.Chrome", capturedAt: now))
        XCTAssertNil(reading.nowPlaying)
    }

    func testArtworkBytesComeAsADataURL() throws {
        let base64 = Data([0xFF, 0xD8]).base64EncodedString()
        let json = #"{"title":"T","artwork":"https://x/a.jpg","artworkData":"data:image/jpeg;base64,\#(base64)","paused":true}"#
        let reading = try XCTUnwrap(YouTubeMusicTab.parse(json, browser: "com.google.Chrome", capturedAt: now))

        XCTAssertEqual(reading.artworkData, Data([0xFF, 0xD8]))
    }

    func testMalformedJSONIsNothing() {
        XCTAssertNil(YouTubeMusicTab.parse("{nope", browser: "com.google.Chrome", capturedAt: now))
    }

    func testTheReplyFlagsAreSplitOff() throws {
        let reply = try XCTUnwrap(YouTubeMusicTab.splitReply(#"YM{"title":"T"}"#))
        XCTAssertTrue(reply.hasYouTubeTab)
        XCTAssertTrue(reply.hasMusicTab)
        XCTAssertEqual(reply.json, #"{"title":"T"}"#)

        let none = try XCTUnwrap(YouTubeMusicTab.splitReply("NN"))
        XCTAssertFalse(none.hasYouTubeTab)
        XCTAssertFalse(none.hasMusicTab)
    }

    func testPageScriptsSurviveAppleScriptQuoting() {
        XCTAssertEqual(YouTubeMusicTab.escaped(#"a "b" \c"#), #"a \"b\" \\c"#)
    }
}
