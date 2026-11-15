import AppKit

/// Dragging an item to a new place on its own shelf.
///
/// It used to be a drop like any other: the item arrived as its staged
/// copy, didn't match itself, and landed a second time — and since the drag
/// counted as a drag *out*, a move removed the original and the shelf hid.
extension ManagedShelf: ShelfReorderHandling {
    var isDraggingOwnItems: Bool {
        ShelfItemDrag.origin?.shelfID == id
    }

    func reorderHover(at point: CGPoint?) {
        let index = point.flatMap(insertionIndex(at:))
        if reorderInsertionIndex != index {
            reorderInsertionIndex = index
        }
    }

    func reorderDrop(at point: CGPoint) {
        defer { reorderInsertionIndex = nil }
        // Nothing left the shelf, so nothing leaves it and it stays up.
        itemsToRemoveAfterDragOut.removeAll()
        hidesAfterDragOut = false
        guard let origin = ShelfItemDrag.origin, let index = insertionIndex(at: point) else { return }
        store.move(origin.itemIDs, to: index)
    }

    /// Only the open shelf has an order to change; the collapsed pile takes
    /// a drop back onto itself as the no-op it is.
    private func insertionIndex(at point: CGPoint) -> Int? {
        guard isExpanded else { return nil }
        let frames = store.items.enumerated().compactMap { index, item in
            itemFrames[item.id].map { (index: index, frame: $0) }
        }
        return ShelfGridGeometry.insertionIndex(for: point, frames: frames, vertical: viewMode == .list)
    }
}
