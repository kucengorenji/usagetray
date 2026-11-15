@testable import UsageTray
import XCTest

@MainActor
final class ShelfItemCodableTests: XCTestCase {
    func testTextItemRoundTripsThroughJSON() throws {
        let original = ShelfItem(text: "hello shelf")

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ShelfItem.self, from: data)

        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.type, .text)
        XCTAssertEqual(decoded.textContent, "hello shelf")
        XCTAssertNil(decoded.url)
        XCTAssertNil(decoded.stagedURL)
    }

    func testURLItemRoundTripsThroughJSON() throws {
        let link = URL(string: "https://example.com/page")!
        let original = ShelfItem(url: link)

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ShelfItem.self, from: data)

        XCTAssertEqual(decoded.type, .url)
        XCTAssertEqual(decoded.url, link)
        XCTAssertEqual(decoded.resolvedURL, link)
    }

    func testArrayOfItemsRoundTrips() throws {
        let items: [ShelfItem] = [
            ShelfItem(text: "note one"),
            ShelfItem(url: URL(string: "https://anthropic.com")!)
        ]

        let data = try JSONEncoder().encode(items)
        let decoded = try JSONDecoder().decode([ShelfItem].self, from: data)

        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded.map(\.id), items.map(\.id))
    }
}
