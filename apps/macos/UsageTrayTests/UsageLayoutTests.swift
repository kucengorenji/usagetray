@testable import UsageTray
import XCTest

/// Every account and every limit on screen at once, sized before drawing.
final class UsageLayoutTests: XCTestCase {
    private let wide: CGFloat = 1800

    func testACardGrowsWithItsLimits() {
        let one = UsageLayout.height(of: .init(windows: 1, hasNote: false))
        let three = UsageLayout.height(of: .init(windows: 3, hasNote: false))

        XCTAssertEqual(three - one, 2 * (UsageLayout.windowRow + UsageLayout.windowSpacing))
        XCTAssertGreaterThan(UsageLayout.height(of: .init(windows: 1, hasNote: true)), one)
    }

    func testEveryCardIsPlacedExactlyOnce() {
        let cards = (0 ..< 7).map { UsageLayout.Card(windows: $0 % 3 + 1, hasNote: $0 == 2) }
        let plan = UsageLayout.plan(for: cards.map { [$0] }, maxWidth: wide)

        XCTAssertEqual(plan.columns.flatMap(\.self).sorted(), Array(0 ..< 7))
    }

    func testFewAccountsStayInOneShortColumn() {
        let plan = UsageLayout.plan(for: [[.init(windows: 2, hasNote: false)]], maxWidth: wide)

        XCTAssertEqual(plan.columns, [[0]])
        XCTAssertEqual(plan.size.width, UsageLayout.cardWidth + 2 * UsageLayout.horizontalInset)
    }

    func testManyAccountsSpreadIntoColumnsInsteadOfScrolling() {
        let cards = Array(repeating: UsageLayout.Card(windows: 2, hasNote: false), count: 8)
        let plan = UsageLayout.plan(for: cards.map { [$0] }, maxWidth: wide)

        XCTAssertGreaterThan(plan.columns.count, 1)
        XCTAssertLessThanOrEqual(plan.size.height, UsageLayout.preferredHeight + 40)
    }

    func testColumnsNeverOutgrowTheScreen() {
        let cards = Array(repeating: UsageLayout.Card(windows: 3, hasNote: true), count: 12)
        let plan = UsageLayout.plan(for: cards.map { [$0] }, maxWidth: 760)

        XCTAssertLessThanOrEqual(plan.size.width, 760)
        XCTAssertEqual(plan.columns.count, 2)
    }

    func testCardsGoToTheShortestColumn() {
        XCTAssertEqual(UsageLayout.pack([100, 40, 40, 40], into: 2), [[0], [1, 2, 3]])
    }

    func testExtrasAddARowEach() {
        let none = UsageLayout.height(of: .init(windows: 1, hasNote: false))
        let two = UsageLayout.height(of: .init(windows: 1, extras: 2, hasNote: false))

        XCTAssertEqual(two - none, UsageLayout.windowSpacing + 2 * UsageLayout.extraRow)
    }

    func testAProvidersAccountsStayInOneColumn() {
        let card = UsageLayout.Card(windows: 1, hasNote: false)
        let plan = UsageLayout.plan(for: [[card, card], [card], [card, card]], maxWidth: wide)

        for group in [[0, 1], [3, 4]] {
            let columns = plan.columns.filter { !Set($0).isDisjoint(with: group) }
            XCTAssertEqual(columns.count, 1, "group \(group) is split")
        }
        XCTAssertEqual(plan.columns.flatMap(\.self).sorted(), Array(0 ..< 5))
    }

    func testAGroupTallerThanTheTabIsSplit() {
        let tall = UsageLayout.Card(windows: 6, hasNote: false)
        let runs = UsageLayout.runs(of: [0, 1, 2, 3], heights: Array(repeating: UsageLayout.height(of: tall), count: 4))

        XCTAssertGreaterThan(runs.count, 1)
        XCTAssertEqual(runs.flatMap(\.self), [0, 1, 2, 3])
    }

    func testTwoTallishAccountsOfOneProviderStayTogether() {
        let card = UsageLayout.Card(windows: 3, extras: 1, hasNote: false)
        let heights = Array(repeating: UsageLayout.height(of: card), count: 2)

        XCTAssertGreaterThan(heights.reduce(0, +), UsageLayout.preferredHeight - UsageLayout.gap)
        XCTAssertEqual(UsageLayout.runs(of: [0, 1], heights: heights), [[0, 1]])
    }

    func testNoAccountsMeansNoColumns() {
        XCTAssertTrue(UsageLayout.plan(for: [], maxWidth: wide).columns.isEmpty)
    }
}
