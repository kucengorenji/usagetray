import CoreGraphics

/// How the Usage tab lays out every account at once: a card per account,
/// every limit in it, cards packed into columns — no selection, no scroll.
///
/// Each part has a fixed height, so the size is known before anything is
/// drawn and the notch can open straight to it. Pure, so it is tested
/// without a window (`UsageLayoutTests`).
nonisolated enum UsageLayout {
    /// One account, as far as layout cares.
    struct Card: Equatable, Sendable {
        let windows: Int
        let hasNote: Bool
    }

    /// The cards, by index, in each column, and the size of the whole tab.
    struct Plan: Equatable, Sendable {
        let columns: [[Int]]
        let size: CGSize
    }

    static let cardWidth: CGFloat = 330
    static let gap: CGFloat = 10
    static let cardPadding: CGFloat = 12
    static let cardHeader: CGFloat = 20
    static let headerSpacing: CGFloat = 8
    /// A limit: its bar on one line, reset and pace under it.
    static let windowRow: CGFloat = 30
    static let windowSpacing: CGFloat = 8
    /// The account's note, at most two lines.
    static let note: CGFloat = 26
    /// "No limits reported", for an account without any.
    static let emptyRow: CGFloat = 14
    /// The tab's own header (last refresh, Refresh) and the gap under it.
    static let tabHeader: CGFloat = 22
    static let tabHeaderSpacing: CGFloat = 8
    /// Padding round the tab inside the notch (`NotchOpenView`).
    static let horizontalInset: CGFloat = 16
    static let topInset: CGFloat = 4
    /// Taller than this and another column is added, while the screen has
    /// room for one.
    static let preferredHeight: CGFloat = 340
    static let maxColumns = 4

    static func height(of card: Card) -> CGFloat {
        let rows = card.windows == 0
            ? emptyRow
            : CGFloat(card.windows) * windowRow + CGFloat(card.windows - 1) * windowSpacing
        return 2 * cardPadding + cardHeader + headerSpacing + rows + (card.hasNote ? windowSpacing + note : 0)
    }

    /// Each card goes to the shortest column so far, in order.
    static func pack(_ heights: [CGFloat], into count: Int) -> [[Int]] {
        guard count > 0 else { return [] }
        var columns = Array(repeating: [Int](), count: count)
        var filled = Array(repeating: CGFloat(0), count: count)
        for (index, height) in heights.enumerated() {
            let shortest = filled.indices.min { filled[$0] < filled[$1] } ?? 0
            columns[shortest].append(index)
            filled[shortest] += (columns[shortest].count > 1 ? gap : 0) + height
        }
        return columns.filter { !$0.isEmpty }
    }

    /// The fewest columns that keep the tab under `preferredHeight`, as
    /// many as fit in `maxWidth` otherwise.
    static func plan(for cards: [Card], maxWidth: CGFloat) -> Plan {
        let heights = cards.map(height(of:))
        let fitting = Int((maxWidth - 2 * horizontalInset + gap) / (cardWidth + gap))
        let limit = max(1, min(maxColumns, fitting, cards.count))
        var chosen = pack(heights, into: limit)
        for count in 1 ... limit {
            let columns = pack(heights, into: count)
            if columnsHeight(columns, heights) <= preferredHeight {
                chosen = columns
                break
            }
        }
        let width = CGFloat(chosen.count) * cardWidth + CGFloat(max(0, chosen.count - 1)) * gap + 2 * horizontalInset
        let height = topInset + tabHeader + tabHeaderSpacing + columnsHeight(chosen, heights)
        return Plan(columns: chosen, size: CGSize(width: width, height: height))
    }

    private static func columnsHeight(_ columns: [[Int]], _ heights: [CGFloat]) -> CGFloat {
        columns.map { column in
            column.map { heights[$0] }.reduce(0, +) + CGFloat(max(0, column.count - 1)) * gap
        }.max() ?? 0
    }
}
