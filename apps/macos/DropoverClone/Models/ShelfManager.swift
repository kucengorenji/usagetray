import AppKit
import Combine
import SwiftUI

/// How the detail view lays its items out.
enum ShelfViewMode: String {
    case grid
    case list
}

/// One open shelf: its own store, its own floating panel, and its own
/// name/pin state.
final class ManagedShelf: ObservableObject, Identifiable {
    let id = UUID()
    @Published var name: String
    /// True once the user has renamed this shelf, so the detail header knows
    /// to show that name instead of the generated "11 Images" summary.
    @Published var hasCustomName: Bool = false
    @Published var isPinned: Bool = false
    /// Collapsed card (the default) vs. the expanded detail view. The panel
    /// resizes itself in response — see `ShelfManager.makeShelf`.
    @Published var isExpanded: Bool = false
    @Published var viewMode: ShelfViewMode = .grid
    /// Set when a drag out of this shelf starts without Shift held, and
    /// acted on by `AppDelegate` when the mouse comes back up (Dropover's
    /// Tip #10: hold Shift to keep the shelf around after dragging out).
    /// Deliberately not `@Published` — it's a one-shot handoff between two
    /// event handlers, not view state.
    var hidesAfterDragOut: Bool = false
    /// The full multi-selection (Cmd/Shift-click, see ShelfView.handleSelection).
    @Published var selectedItemIDs: Set<ShelfItem.ID> = []
    /// The most recently explicitly-clicked item — the anchor for Shift-click
    /// range selection, and where Quick Look (Space) starts.
    @Published var lastSelectedItemID: ShelfItem.ID?
    let store: ShelfStore
    private(set) var panel: FloatingPanel<ShelfView>!
    /// Held here so the subscription dies with the shelf it drives.
    fileprivate var cancellables: Set<AnyCancellable> = []

    init(name: String, store: ShelfStore) {
        self.name = name
        self.store = store
    }

    fileprivate func attach(_ panel: FloatingPanel<ShelfView>) {
        self.panel = panel
        panel.quickLookProvider = self
    }

    /// Breaks the FloatingPanel → NSHostingView → ShelfView → ManagedShelf
    /// reference chain (ShelfView holds `shelf: ManagedShelf` as an
    /// `@ObservedObject`) — without this, a discarded shelf's whole panel +
    /// SwiftUI view tree would never actually deallocate, cycle or not,
    /// since `panel` itself keeps retaining it. Called only from
    /// `ShelfManager.discardIfEmpty`, once this shelf is no longer reachable
    /// any other way.
    fileprivate func teardown() {
        panel.teardownContent()
    }
}

extension ManagedShelf: QuickLookProviding {
    /// Text items have no file to preview, so they're excluded here rather
    /// than passed to Quick Look as a broken entry.
    var quickLookURLs: [URL] {
        store.items.compactMap(\.resolvedURL)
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
        return createShelf()
    }

    /// Always a brand-new, session-only shelf, never a reused one — what the
    /// menu bar and notch drop targets create. Dropping onto one of those is
    /// an explicit "collect this somewhere new", unlike shake's "give me a
    /// shelf", so it shouldn't land in whatever shelf happens to be open.
    @discardableResult
    func createShelf() -> ManagedShelf {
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

    /// Removes an empty, non-default shelf and tears down its panel.
    ///
    /// Extra shelves used to just hide forever on close and stay in
    /// `shelves` for the rest of the app's run — combined with the
    /// FloatingPanel/ShelfView/ManagedShelf reference cycle `teardown()`
    /// breaks, a session with several pin-then-shake cycles would leak a
    /// full NSPanel + SwiftUI view tree per cycle, unboundedly, for as long
    /// as the app kept running. An empty shelf has nothing to lose by being
    /// discarded outright; one with items is still just hidden (unchanged
    /// from before), so shaking again while nothing's pinned still finds
    /// and reuses it rather than surprising the user with an empty new one.
    func discardIfEmpty(_ shelf: ManagedShelf) {
        guard shelf !== defaultShelf else { return }
        guard shelf.store.items.isEmpty else { return }
        guard let index = shelves.firstIndex(where: { $0 === shelf }) else { return }
        shelves.remove(at: index)
        shelf.teardown()
    }

    private func makeShelf(name: String, persistent: Bool) -> ManagedShelf {
        let store = ShelfStore(persistence: persistent ? .shared : nil)
        let managed = ManagedShelf(name: name, store: store)

        let view = ShelfView(
            shelf: managed,
            onClose: { [weak self, weak managed] in
                // Closing releases a pin too: otherwise a pinned shelf
                // hidden via its own close button would become unreachable
                // (summonShelf() deliberately skips pinned shelves, and
                // there's no separate shelf switcher to bring it back).
                managed?.isPinned = false
                managed?.panel.orderOut(nil)
                // Deferred so this shelf's own close button finishes
                // handling its tap before we potentially tear down the view
                // hierarchy it's part of.
                DispatchQueue.main.async {
                    guard let managed else { return }
                    self?.discardIfEmpty(managed)
                }
            }
        )
        managed.attach(FloatingPanel(contentView: view))

        // Expanding and collapsing changes the shelf's fixed size, and the
        // panel has to follow. Driven from here rather than from inside
        // ShelfView so the AppKit side stays out of the SwiftUI view, the
        // same split the rest of this file already keeps.
        managed.$isExpanded
            .removeDuplicates()
            .sink { [weak managed] expanded in
                managed?.panel.animateResize(to: ShelfMetrics.size(expanded: expanded))
            }
            .store(in: &managed.cancellables)

        return managed
    }
}
