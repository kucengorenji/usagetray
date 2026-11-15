@testable import UsageTray
import XCTest

/// `usagetray-media-clients.pl`'s output, as measured with YouTube Music
/// playing, a YouTube video paused and VLC open.
final class MediaClientsStreamTests: XCTestCase {
    private var stream = MediaClientsStream()

    private let measured = #"""
    {"clients":[{"displayName":"YouTube Music","artist":"Fred again..","title":"Victory Lap","elapsedTime":123.2,"duration":165.8,"album":"USB","bundleIdentifier":"com.google.Chrome.app.cinhimbnkkaeohfgghhklpknlkffjgod","timestamp":1794714798.2,"playbackRate":1},{"displayName":"Google Chrome","artist":"NetworkChuck","title":"you need to use Herdr","elapsedTime":514.3,"duration":1230.5,"album":"","bundleIdentifier":"com.google.Chrome","timestamp":1794714468.2,"playbackRate":0},{"displayName":"VLC","bundleIdentifier":"org.videolan.vlc"}]}
    """#

    func testEveryClientIsRead() throws {
        let clients = try XCTUnwrap(stream.feed(measured))

        XCTAssertEqual(clients.map(\.bundleIdentifier), ["com.google.Chrome.app.cinhimbnkkaeohfgghhklpknlkffjgod", "com.google.Chrome", "org.videolan.vlc"])
        XCTAssertEqual(clients.map(\.isYouTubeMusic), [true, false, false])

        let music = try XCTUnwrap(clients[0].nowPlaying)
        XCTAssertEqual(music.title, "Victory Lap")
        XCTAssertEqual(music.album, "USB")
        XCTAssertTrue(music.isPlaying)
        XCTAssertEqual(try XCTUnwrap(music.timestamp).timeIntervalSince1970, 1_794_714_798.2, accuracy: 0.001)

        let video = try XCTUnwrap(clients[1].nowPlaying)
        XCTAssertFalse(video.isPlaying)
        XCTAssertNil(video.album, "empty strings are absent")

        XCTAssertNil(clients[2].nowPlaying, "a client with no title has nothing playing")
    }

    func testArtworkSentOnceIsRemembered() throws {
        let cover = Data([0xFF, 0xD8]).base64EncodedString()
        stream.feed(#"{"clients":[{"bundleIdentifier":"a","title":"T","playbackRate":1,"artworkData":"\#(cover)"}]}"#)
        let next = try XCTUnwrap(stream.feed(#"{"clients":[{"bundleIdentifier":"a","title":"T","playbackRate":0}]}"#))

        XCTAssertEqual(next.first?.nowPlaying?.artworkData, Data([0xFF, 0xD8]))
    }

    func testMalformedLinesAreIgnored() {
        XCTAssertNil(stream.feed("{\"clients\":["))
        XCTAssertNil(stream.feed(#"{"error":"MediaRemote symbols missing"}"#))
    }
}
