@testable import UsageTray
import XCTest

/// mediaremote-adapter's `stream --micros` output, as it actually arrives.
final class NowPlayingStreamTests: XCTestCase {
    private var stream = NowPlayingStream()

    private let full = #"""
    {"type":"data","diff":false,"payload":{"durationMicros":199986666,"timestampEpochMicros":1794711859042787,"album":"I've Already Loved You","elapsedTimeMicros":190326971,"playbackRate":1,"bundleIdentifier":"com.google.Chrome.app.cinhim","title":"The Reason Why I'm Here","artist":"Conway Twitty","contentItemIdentifier":"E7A8","playing":true}}
    """#

    func testAFullPayloadIsTheWholeState() throws {
        let update = try XCTUnwrap(stream.feed(full))
        let playing = try XCTUnwrap(update.nowPlaying)

        XCTAssertEqual(playing.title, "The Reason Why I'm Here")
        XCTAssertEqual(playing.artist, "Conway Twitty")
        XCTAssertEqual(playing.bundleIdentifier, "com.google.Chrome.app.cinhim")
        XCTAssertEqual(try XCTUnwrap(playing.duration), 199.986666, accuracy: 0.000001)
        XCTAssertEqual(try XCTUnwrap(playing.elapsedTime), 190.326971, accuracy: 0.000001)
        XCTAssertEqual(try XCTUnwrap(playing.timestamp).timeIntervalSince1970, 1_794_711_859.042787, accuracy: 0.001)
        XCTAssertTrue(playing.isPlaying)
    }

    func testADiffUpdatesOnlyWhatChangedAndNullRemoves() throws {
        stream.feed(full)
        let update = try XCTUnwrap(stream.feed(#"{"type":"data","diff":true,"payload":{"playing":false,"artist":null}}"#))
        let playing = try XCTUnwrap(update.nowPlaying)

        XCTAssertFalse(playing.isPlaying)
        XCTAssertNil(playing.artist)
        XCTAssertEqual(playing.title, "The Reason Why I'm Here", "untouched keys stay")
    }

    func testAnEmptyPayloadMeansNothingIsPlaying() throws {
        stream.feed(full)
        let update = try XCTUnwrap(stream.feed(#"{"type":"data","diff":false,"payload":{}}"#))
        XCTAssertNil(update.nowPlaying)
    }

    func testANonDiffPayloadReplacesEverything() throws {
        stream.feed(full)
        let update = try XCTUnwrap(stream.feed(#"{"type":"data","diff":false,"payload":{"bundleIdentifier":"com.spotify.client","title":"Other","playing":false}}"#))
        let playing = try XCTUnwrap(update.nowPlaying)

        XCTAssertEqual(playing.bundleIdentifier, "com.spotify.client")
        XCTAssertNil(playing.artist, "nothing carried over from the previous track")
        XCTAssertNil(playing.duration)
    }

    func testMalformedOrForeignLinesChangeNothing() {
        stream.feed(full)
        XCTAssertNil(stream.feed("{\"type\":\"data\",\"diff\":true,\"payl"))
        XCTAssertNil(stream.feed("not json"))
        XCTAssertNil(stream.feed(#"{"type":"error","payload":{}}"#))
        XCTAssertEqual(stream.feed(#"{"type":"data","diff":true,"payload":{}}"#)?.nowPlaying?.title, "The Reason Why I'm Here")
    }

    func testMediaWithoutATitleIsNothing() throws {
        let update = try XCTUnwrap(stream.feed(#"{"type":"data","diff":false,"payload":{"bundleIdentifier":"x","title":"","playing":true}}"#))
        XCTAssertNil(update.nowPlaying)
    }

    func testArtworkIsDecodedFromBase64() throws {
        stream.feed(full)
        let base64 = Data([0xFF, 0xD8, 0xFF]).base64EncodedString()
        let update = try XCTUnwrap(stream.feed(#"{"type":"data","diff":true,"payload":{"artworkData":"\#(base64)"}}"#))
        XCTAssertEqual(update.nowPlaying?.artworkData, Data([0xFF, 0xD8, 0xFF]))
    }

    // MARK: - Elapsed time

    private func track(elapsed: TimeInterval, playing: Bool, rate: Double = 1) -> NowPlaying {
        NowPlaying(
            bundleIdentifier: "x", title: "t", duration: 100, elapsedTime: elapsed,
            timestamp: Date(timeIntervalSince1970: 1000), playbackRate: rate, isPlaying: playing
        )
    }

    func testElapsedTimeAdvancesWhilePlaying() {
        let now = Date(timeIntervalSince1970: 1010)
        XCTAssertEqual(track(elapsed: 20, playing: true).elapsed(at: now), 30)
        XCTAssertEqual(track(elapsed: 20, playing: true, rate: 2).elapsed(at: now), 40)
    }

    func testElapsedTimeHoldsWhilePaused() {
        XCTAssertEqual(track(elapsed: 20, playing: false).elapsed(at: Date(timeIntervalSince1970: 1010)), 20)
    }

    func testElapsedTimeNeverRunsPastTheEnd() {
        XCTAssertEqual(track(elapsed: 95, playing: true).elapsed(at: Date(timeIntervalSince1970: 1100)), 100)
        XCTAssertEqual(track(elapsed: 95, playing: true).progress(at: Date(timeIntervalSince1970: 1100)), 1)
    }

    // MARK: - Lines

    func testLinesArriveInPieces() {
        var buffer = LineBuffer()
        XCTAssertEqual(buffer.append(Data("{\"a\":".utf8)), [])
        XCTAssertEqual(buffer.append(Data("1}\n{\"b\"".utf8)), ["{\"a\":1}"])
        XCTAssertEqual(buffer.append(Data(":2}\n\n".utf8)), ["{\"b\":2}"])
    }
}
