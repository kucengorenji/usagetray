import SwiftUI

/// Where things are in the shelf's grid or list, as the pointer sees it —
/// for rubber-band selection, and for where a dragged item would land.
///
/// Pure functions over item frames, so the rules are testable without a
/// window. Frames and points share one space: SwiftUI's `.global`, which in
/// a hosting view is the view's own top-left-origin coordinates.
enum ShelfGridGeometry {
    /// The items a rubber band touches.
    static func items(in rect: CGRect, frames: [ShelfItem.ID: CGRect]) -> Set<ShelfItem.ID> {
        Set(frames.filter { $0.value.intersects(rect) }.keys)
    }

    /// Where an item dropped at `point` goes, as an index into the shelf's
    /// items; nil when no item is on screen to measure against.
    ///
    /// Everything laid out before the point — every row above it, and in
    /// its own row whatever is left of it (above it, in a list) — comes
    /// first; the drop goes straight after the last of those. Only items on
    /// screen have frames (the grid is lazy), which is why this counts from
    /// the last one *before* the point rather than counting them all.
    static func insertionIndex(for point: CGPoint, frames: [(index: Int, frame: CGRect)], vertical: Bool) -> Int? {
        guard !frames.isEmpty else { return nil }
        let before = frames.filter { entry in
            if entry.frame.maxY <= point.y { return true }
            guard entry.frame.minY <= point.y else { return false }
            return vertical ? entry.frame.midY < point.y : entry.frame.midX < point.x
        }
        if let last = before.max(by: { $0.index < $1.index }) {
            return last.index + 1
        }
        return frames.map(\.index).min()
    }
}

/// Each tile's or row's frame, gathered up to the detail view.
struct ShelfItemFramesKey: PreferenceKey {
    static var defaultValue: [ShelfItem.ID: CGRect] = [:]
    static func reduce(value: inout [ShelfItem.ID: CGRect], nextValue: () -> [ShelfItem.ID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// Reports this item's frame for rubber-band selection and reordering.
    func reportsShelfItemFrame(_ id: ShelfItem.ID) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(key: ShelfItemFramesKey.self, value: [id: proxy.frame(in: .global)])
            }
        )
    }
}
