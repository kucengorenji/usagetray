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

    /// Format strings keep their placeholders, in order, or a translated
    /// toast would crash or print the wrong number.
    func testEveryTranslationKeepsItsPlaceholders() throws {
        let path = try XCTUnwrap(try indonesian().path(forResource: "Localizable", ofType: "strings"))
        let table = try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String])
        XCTAssertGreaterThan(table.count, 200)
        let placeholder = try NSRegularExpression(pattern: "%(lld|@|d|%)")
        func placeholders(_ string: String) -> [String] {
            placeholder.matches(in: string, range: NSRange(string.startIndex..., in: string)).map { (string as NSString).substring(with: $0.range) }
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
