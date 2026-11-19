@testable import UsageTray
import XCTest

@MainActor
final class YouTubeMusicQueueTests: XCTestCase {
    func testTheBrowserIsTheWebAppsPrefix() {
        XCTAssertEqual(YouTubeMusicQueue.browser(ofWebApp: "com.google.Chrome.app.cinhimbnkkaeohfgghhklpknlkffjgod"), "com.google.Chrome")
        XCTAssertEqual(YouTubeMusicQueue.browser(ofWebApp: "com.brave.Browser.app.cinhimbnkkaeohfgghhklpknlkffjgod"), "com.brave.Browser")
        XCTAssertNil(YouTubeMusicQueue.browser(ofWebApp: "com.github.th-ch.youtube-music"), "a desktop app has no browser")
        XCTAssertNil(YouTubeMusicQueue.browser(ofWebApp: "com.evil\"x.app.id"), "never anything that could break out of the script")
    }

    func testQueueItemsDecodeFromThePage() throws {
        let json = """
        [{"i":0,"t":"Taisetsunakoto","a":"FuwariP","d":"6:10","u":"https://i.ytimg.com/a.jpg","c":true},
         {"i":1,"t":"Next song","a":"","d":"","u":null,"c":false},
         {"i":2,"t":"Bare"}]
        """
        let items = try JSONDecoder().decode([QueueItem].self, from: Data(json.utf8))
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items[0].title, "Taisetsunakoto")
        XCTAssertTrue(items[0].isCurrent)
        XCTAssertEqual(items[0].thumbnail, URL(string: "https://i.ytimg.com/a.jpg"))
        XCTAssertNil(items[1].thumbnail)
        XCTAssertFalse(items[2].isCurrent)
        XCTAssertEqual(items[2].artist, "")
    }

    func testAnUnchangedQueueIsJustAnEqualsSign() {
        XCTAssertEqual(YouTubeMusicQueue.parse("="), .unchanged)
    }

    func testAChangedQueueComesAfterItsHash() {
        let read = YouTubeMusicQueue.parse("123\n[{\"i\":0,\"t\":\"Song\"}]")
        guard case let .changed(items, hash) = read else { return XCTFail("expected a changed queue") }
        XCTAssertEqual(hash, "123")
        XCTAssertEqual(items.map(\.title), ["Song"])
    }

    func testAnswersThatAreNotTheScriptsAreRejected() {
        XCTAssertNil(YouTubeMusicQueue.parse("[]"), "no hash")
        XCTAssertNil(YouTubeMusicQueue.parse("12a\n[]"), "a hash is only digits")
        XCTAssertNil(YouTubeMusicQueue.parse("12\nnot json"))
    }
}
