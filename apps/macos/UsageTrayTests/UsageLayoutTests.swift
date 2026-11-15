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
        let plan = UsageLayout.plan(for: cards, maxWidth: wide)

        XCTAssertEqual(plan.columns.flatMap(\.self).sorted(), Array(0 ..< 7))
    }

    func testFewAccountsStayInOneShortColumn() {
        let plan = UsageLayout.plan(for: [.init(windows: 2, hasNote: false)], maxWidth: wide)

        XCTAssertEqual(plan.columns, [[0]])
        XCTAssertEqual(plan.size.width, UsageLayout.cardWidth + 2 * UsageLayout.horizontalInset)
    }

    func testManyAccountsSpreadIntoColumnsInsteadOfScrolling() {
        let cards = Array(repeating: UsageLayout.Card(windows: 2, hasNote: false), count: 8)
        let plan = UsageLayout.plan(for: cards, maxWidth: wide)

        XCTAssertGreaterThan(plan.columns.count, 1)
        XCTAssertLessThanOrEqual(plan.size.height, UsageLayout.preferredHeight + 40)
    }

    func testColumnsNeverOutgrowTheScreen() {
        let cards = Array(repeating: UsageLayout.Card(windows: 3, hasNote: true), count: 12)
        let plan = UsageLayout.plan(for: cards, maxWidth: 760)

        XCTAssertLessThanOrEqual(plan.size.width, 760)
        XCTAssertEqual(plan.columns.count, 2)
    }

    func testCardsGoToTheShortestColumn() {
        XCTAssertEqual(UsageLayout.pack([100, 40, 40, 40], into: 2), [[0], [1, 2, 3]])
    }

    func testNoAccountsMeansNoColumns() {
        XCTAssertTrue(UsageLayout.plan(for: [], maxWidth: wide).columns.isEmpty)
    }
}
