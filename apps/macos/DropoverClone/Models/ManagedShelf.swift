import AppKit
import Combine
import SwiftUI

/// One open shelf: its own store, its own floating panel, and its own
/// name/pin state.
final class ManagedShelf: ObservableObject, Identifiable {
    let id = UUID()
    @Published var name: String
    /// True once the user has renamed this shelf, so the detail header knows
    /// to show that name instead of the generated "11 Images" summary.
    @Published var hasCustomName: Bool = false
    @Published var isPinned: Bool = false
    /// What this shelf is tinted, so several open at once can be told apart
    /// from across the screen and in the menu bar list.
    @Published var colour: ShelfColour = .default
    /// Which edge this shelf is parked against, if any.
    @Published var dockedEdge: ShelfDock.Edge?
    /// True once a docked shelf has pulled itself in, leaving a strip
    /// showing. Not persisted: a shelf comes back extended, because a
    /// retracted one on launch looks like a rendering bug.
    @Published var isRetracted = false
    /// Collapsed card (the default) vs. the expanded detail view. The panel
    /// resizes itself in response — see `ShelfManager.makeShelf`.
    @Published var isExpanded: Bool = false
    @Published var viewMode: ShelfViewMode = .grid
    /// Drops still being loaded into this shelf. `ShelfDropLoader` reads its
    /// providers asynchronously, so between the drop landing and the items
    /// arriving the store is still empty — long enough for a close to
    /// discard the shelf out from under the load, and for everything that
    /// was just dropped to be added to a store nothing can reach any more.
    /// Deliberately not `@Published`: it gates teardown, it isn't view state.
    var pendingDropCount = 0 {
        didSet {
            hasDropInFlight = pendingDropCount > 0
            updateReceivingIndicator()
        }
    }

    /// A drop is being read *right now*. Immediate, unlike
    /// `isReceivingDrop` — the shelf holds its lifted pose while this is
    /// true, so the give when items land belongs to the same gesture as the
    /// drop rather than arriving afterwards as a separate bounce.
    @Published private(set) var hasDropInFlight = false

    /// Whether a drop has been waiting long enough to be worth saying so.
    ///
    /// `pendingDropCount` gates teardown; this is the same fact as *view*
    /// state, with one difference. Loading a drop is asynchronous, and the
    /// gap between letting go and the items appearing used to be silent —
    /// which is exactly the moment a drop feels like it missed. But most
    /// drops finish in well under a frame, and a spinner that flashes for
    /// 40ms is worse than no spinner at all. So this only turns on once a
    /// drop has actually taken long enough to notice.
    @Published private(set) var isReceivingDrop = false

    /// Long enough that an instant drop never shows a spinner, short enough
    /// that a slow one isn't silent.
    private static let receivingIndicatorDelay: TimeInterval = 0.18

    private func updateReceivingIndicator() {
        guard pendingDropCount > 0 else {
            isReceivingDrop = false
            return
        }
        guard !isReceivingDrop else { return }

        DispatchQueue.main.asyncAfter(deadline: .now() + Self.receivingIndicatorDelay) { [weak self] in
            guard let self, pendingDropCount > 0 else { return }
            isReceivingDrop = true
        }
    }

    /// Set when a drag out of this shelf starts without Shift held, and
    /// acted on by `AppDelegate` when the mouse comes back up (Dropover's
    /// Tip #10: hold Shift to keep the shelf around after dragging out).
    /// Deliberately not `@Published` — it's a one-shot handoff between two
    /// event handlers, not view state.
    var hidesAfterDragOut: Bool = false
    /// Items whose drag out asked for a move — removed once the drag has
    /// ended, never before, since ordering them away mid-drag would cancel
    /// the drag session carrying them. See `finishDragOut(operation:)`.
    var itemsToRemoveAfterDragOut: Set<ShelfItem.ID> = []

    /// Settles a drag out that asked to move its items.
    ///
    /// Only a drop something accepted takes them off the shelf: a drag
    /// dropped nowhere, or cancelled, ends with no operation and leaves them
    /// where they were. They leave by `detach`, which keeps the staged file —
    /// the destination may still be reading it once the drag is over, and the
    /// launch sweep reclaims it.
    func finishDragOut(operation: NSDragOperation) {
        let moved = itemsToRemoveAfterDragOut
        itemsToRemoveAfterDragOut.removeAll()
        guard !operation.isEmpty else { return }
        for item in store.items where moved.contains(item.id) {
            store.detach(item)
        }
    }

    /// The full multi-selection (Cmd/Shift-click, see ShelfView.handleSelection).
    @Published var selectedItemIDs: Set<ShelfItem.ID> = []
    /// The most recently explicitly-clicked item — the anchor for Shift-click
    /// range selection, and where Quick Look (Space) starts.
    @Published var lastSelectedItemID: ShelfItem.ID?
    let store: ShelfStore
    /// Everything about this shelf worth writing to disk.
    var persisted: PersistedShelf {
        PersistedShelf(
            id: id,
            name: name,
            hasCustomName: hasCustomName,
            isPinned: isPinned,
            colourName: colour == .default ? nil : colour.rawValue,
            dockedEdge: dockedEdge,
            items: store.items
        )
    }

    private(set) var panel: FloatingPanel<ShelfView>!
    /// Held here so the subscription dies with the shelf it drives.
    var cancellables: Set<AnyCancellable> = []

    init(name: String, store: ShelfStore) {
        self.name = name
        self.store = store
    }

    func attach(_ panel: FloatingPanel<ShelfView>) {
        self.panel = panel
        panel.onDragEnded = { [weak self] operation in
            self?.finishDragOut(operation: operation)
        }
        panel.quickLookProvider = self
        panel.keyCommandHandler = self
    }

    /// Breaks the FloatingPanel → NSHostingView → ShelfView → ManagedShelf
    /// reference chain (ShelfView holds `shelf: ManagedShelf` as an
    /// `@ObservedObject`) — without this, a discarded shelf's whole panel +
    /// SwiftUI view tree would never actually deallocate, cycle or not,
    /// since `panel` itself keeps retaining it. Called only from
    /// `ShelfManager.discardIfEmpty`, once this shelf is no longer reachable
    /// any other way.
    func teardown() {
        panel.teardownContent()
    }
}

/// The keyboard commands the shelf answers while it has focus. Kept on the
/// shelf rather than in the view so they work the same whether the collapsed
/// card or the detail view is showing.
extension ManagedShelf: ShelfKeyCommandHandling {
    func copyContents() {
        guard !store.items.isEmpty else { return }
        InstantActionsService.shared.copyToPasteboard(items: store.items)
    }

    func pasteIntoShelf() {
        ShelfDropLoader.loadItems(from: NSPasteboard.general) { [weak self] items in
            guard let self else { return }
            for item in items {
                store.add(item)
            }
        }
    }

    func clearContents() {
        store.clear()
    }

    /// Moves the selection one item along, clamped at both ends. With
    /// nothing selected yet, → starts at the first item and ← at the last,
    /// so the first arrow press always lands somewhere.
    func moveSelection(by offset: Int) {
        let items = store.items
        guard !items.isEmpty else { return }

        let current = lastSelectedItemID.flatMap { id in items.firstIndex { $0.id == id } }
        let next: Int = if let current {
            QuickLookNavigation.index(from: current, offset: offset, count: items.count)
        } else {
            offset > 0 ? 0 : items.count - 1
        }

        lastSelectedItemID = items[next].id
        selectedItemIDs = [items[next].id]
    }
}

extension ManagedShelf: QuickLookProviding {
    /// Text items have no file to preview, so they're excluded here rather
    /// than passed to Quick Look as a broken entry.
    var quickLookURLs: [URL] {
        store.items.compactMap(\.resolvedURL)
    }

    /// The preview moved; the shelf's selection goes with it.
    func selectPreviewItem(at index: Int) {
        let previewable = store.items.filter { $0.resolvedURL != nil }
        guard previewable.indices.contains(index) else { return }
        lastSelectedItemID = previewable[index].id
        selectedItemIDs = [previewable[index].id]
    }

    var quickLookSelectedIndex: Int {
        let previewableItems = store.items.filter { $0.resolvedURL != nil }
        guard let lastSelectedItemID, let index = previewableItems.firstIndex(where: { $0.id == lastSelectedItemID }) else {
            return 0
        }
        return index
    }
}
