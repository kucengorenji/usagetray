import AppKit
import SwiftUI

/// One open shelf: its own store, its own floating panel, and its own
/// name/pin state.
final class ManagedShelf: ObservableObject, Identifiable {
    let id = UUID()
    @Published var name: String
    @Published var isPinned: Bool = false
    /// The full multi-selection (Cmd/Shift-click, see ShelfView.handleSelection).
    @Published var selectedItemIDs: Set<ShelfItem.ID> = []
    /// The most recently explicitly-clicked item — the anchor for Shift-click
    /// range selection, and where Quick Look (Space) starts.
    @Published var lastSelectedItemID: ShelfItem.ID?
    let store: ShelfStore
    private(set) var panel: FloatingPanel<ShelfView>!

    init(name: String, store: ShelfStore) {
        self.name = name
        self.store = store
    }

    fileprivate func attach(_ panel: FloatingPanel<ShelfView>) {
        self.panel = panel
        panel.quickLookProvider = self
    }
}

extension ManagedShelf: QuickLookProviding {
    /// Text items have no file to preview, so they're excluded here rather
    /// than passed to Quick Look as a broken entry.
    var quickLookURLs: [URL] {
        store.items.compactMap { $0.resolvedURL }
    }

    var quickLookSelectedIndex: Int {
        let previewableItems = store.items.filter { $0.resolvedURL != nil }
        guard let lastSelectedItemID, let index = previewableItems.firstIndex(where: { $0.id == lastSelectedItemID }) else {
            return 0
        }
        return index
    }
}

/// Owns every open shelf, enabling Dropover's actual multi-shelf gesture:
/// shake normally reuses the one shelf you already have, but pinning it
/// (so it stays put through other work) makes the next shake spin up a
/// brand-new one instead of fighting over the pinned one.
///
/// Only the first shelf created (`createDefaultShelf`) is persisted across
/// launches — matching what the app had as a single shelf before this
/// existed. Extra shelves are deliberately session-only: they exist to give
/// you a second (third, ...) surface to drag into *right now*, not another
/// permanent fixture to manage between launches.
final class ShelfManager {
    private(set) var shelves: [ManagedShelf] = []
    private var nextShelfNumber = 2 // the default shelf is just "Shelf"

    @discardableResult
    func createDefaultShelf() -> ManagedShelf {
        let shelf = makeShelf(name: "Shelf", persistent: true)
        shelves.append(shelf)
        return shelf
    }

    /// The shake/hotkey entry point: reuses the most recently created shelf
    /// that isn't pinned, or creates a new one if every existing shelf is
    /// currently pinned.
    func summonShelf() -> ManagedShelf {
        if let existing = shelves.last(where: { !$0.isPinned }) {
            return existing
        }
        let shelf = makeShelf(name: "Shelf \(nextShelfNumber)", persistent: false)
        nextShelfNumber += 1
        shelves.append(shelf)
        return shelf
    }

    /// The default shelf specifically — what the hotkey and menu bar item
    /// target, so there's always one predictable shortcut destination
    /// regardless of how many extra shelves shake has spun up.
    var defaultShelf: ManagedShelf? {
        shelves.first
    }

    private func makeShelf(name: String, persistent: Bool) -> ManagedShelf {
        let store = ShelfStore(persistence: persistent ? .shared : nil)
        let managed = ManagedShelf(name: name, store: store)

        let view = ShelfView(
            shelf: managed,
            onClose: { [weak managed] in
                // Closing releases a pin too: otherwise a pinned shelf
                // hidden via its own close button would become unreachable
                // (summonShelf() deliberately skips pinned shelves, and
                // there's no separate shelf switcher to bring it back).
                managed?.isPinned = false
                managed?.panel.orderOut(nil)
            }
        )
        managed.attach(FloatingPanel(contentView: view))
        return managed
    }
}
