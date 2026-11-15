@testable import UsageTray
import XCTest

/// UsageTray speaks Indonesian when asked to — System Settings → Language &
/// Region → Applications, or an Indonesian system.
@MainActor
final class LocalizationTests: XCTestCase {
    private func indonesian() throws -> Bundle {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "id", ofType: "lproj"), "the app ships no Indonesian table")
        return try XCTUnwrap(Bundle(path: path))
    }

    func testTheShelfIsTranslated() throws {
        let bundle = try indonesian()
        XCTAssertEqual(bundle.localizedString(forKey: "Paste Clipboard", value: nil, table: nil), "Tempel Clipboard")
        XCTAssertEqual(bundle.localizedString(forKey: "Reveal in Finder", value: nil, table: nil), "Tampilkan di Finder")
    }

    /// Format strings keep their placeholders, or a translated toast would
    /// crash or print the wrong number: in order, unless the translation
    /// numbers them (`%2$@`) to put them in its own order.
    func testEveryTranslationKeepsItsPlaceholders() throws {
        let path = try XCTUnwrap(try indonesian().path(forResource: "Localizable", ofType: "strings"))
        let table = try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String])
        XCTAssertGreaterThan(table.count, 200)
        let placeholder = try NSRegularExpression(pattern: "%(?:([0-9]+)\\$)?(lld|@|d|%)")
        func placeholders(_ string: String) -> [String] {
            let matches = placeholder.matches(in: string, range: NSRange(string.startIndex..., in: string))
            let found = matches.enumerated().map { offset, match in
                let ns = string as NSString
                let position = match.range(at: 1).location == NSNotFound ? offset + 1 : Int(ns.substring(with: match.range(at: 1))) ?? 0
                return (position, "%" + ns.substring(with: match.range(at: 2)))
            }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
        for (key, value) in table {
            XCTAssertEqual(placeholders(key), placeholders(value), "“\(key)” → “\(value)”")
        }
    }

    func testSummariesUseTheLocalisedNouns() {
        // The test host runs in English; the nouns are looked up, not built.
        XCTAssertEqual(ShelfItemSummary.title(for: [ShelfItem(text: "a"), ShelfItem(text: "b")]), "2 Snippets")
    }
}
