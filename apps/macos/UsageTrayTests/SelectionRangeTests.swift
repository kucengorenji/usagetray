@testable import UsageTray
import XCTest

/// Exercises the same range-selection math ShelfView.handleSelection uses
/// for Shift-click, applied directly to a ShelfStore's items so it doesn't
/// need a SwiftUI view under test.
@MainActor
final class SelectionRangeTests: XCTestCase {
    private func rangeSelection(items: [ShelfItem], anchorID: ShelfItem.ID, targetID: ShelfItem.ID) -> Set<ShelfItem.ID>? {
        guard let anchorIndex = items.firstIndex(where: { $0.id == anchorID }),
              let targetIndex = items.firstIndex(where: { $0.id == targetID })
        else {
            return nil
        }
        let range = anchorIndex <= targetIndex ? anchorIndex ... targetIndex : targetIndex ... anchorIndex
        return Set(items[range].map(\.id))
    }

    func testForwardRangeSelectsInclusiveSpan() {
        let items = (0 ..< 5).map { ShelfItem(text: "item \($0)") }

        let selected = rangeSelection(items: items, anchorID: items[1].id, targetID: items[3].id)

        XCTAssertEqual(selected, Set([items[1].id, items[2].id, items[3].id]))
    }

    func testBackwardRangeIsOrderIndependent() {
        let items = (0 ..< 5).map { ShelfItem(text: "item \($0)") }

        let selected = rangeSelection(items: items, anchorID: items[3].id, targetID: items[1].id)

        XCTAssertEqual(selected, Set([items[1].id, items[2].id, items[3].id]))
    }

    func testSameAnchorAndTargetSelectsJustThatOne() {
        let items = (0 ..< 3).map { ShelfItem(text: "item \($0)") }

        let selected = rangeSelection(items: items, anchorID: items[1].id, targetID: items[1].id)

        XCTAssertEqual(selected, Set([items[1].id]))
    }
}
