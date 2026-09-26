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
    /// The colour this shelf is showing, or nil when it is showing none.
    ///
    /// A pinned shelf always shows one: pinning is how several shelves come
    /// to be on screen at the same time, and identical cards are no use
    /// then. An unpinned shelf shows a colour only if it was given one.
    var indicatorColour: Color? {
        guard colour.isTinted else { return nil }
        return colour.tint
    }

    /// Collapsed card (the default) vs. the expanded detail view. The panel
    /// resizes itself in response — see `ShelfManager.makeShelf`.
    @Published var isExpanded: Bool = false
    @Published var viewMode: ShelfViewMode = .grid
    /// A drag is hovering over this shelf, so the card can say it will land
    /// here. Set from AppKit, since that is where the drop is handled.
    @Published var isDropTargeted = false
    /// Where the card sits inside its window while it changes size, in the
    /// window's top-left coordinates; nil when it simply fills the window
    /// inside its margin, which is always, except mid-transition. See
    /// `animateCard(to:)`.
    @Published var cardFrameInWindow: CGRect?
    /// Where the backdrop is laid out mid-transition: the card before and
    /// after, together. Still while the card's frame moves over it.
    @Published var cardCanvasInWindow: CGRect?
    /// Bumped each time the panel comes on screen, so the card can play its
    /// arrival — in SwiftUI, rather than by resizing the window.
    @Published var arrivals = 0
    /// The size change in flight, so a newer one can supersede it.
    var cardTransition: UUID?

    /// When this shelf was last closed, for the menu bar's Recently Closed
    /// list. Session-only: a relaunch brings every shelf back hidden anyway.
    var closedAt: Date?
    /// Where a drag of this shelf's own items would land, while one is over
    /// it — the detail view draws a marker there.
    @Published var reorderInsertionIndex: Int?
    /// Each visible tile's frame, reported by the detail view. Not
    /// published: it changes on every scroll, and nothing redraws from it.
    var itemFrames: [ShelfItem.ID: CGRect] = [:]
    /// The toast showing along the bottom, if any — see `showStatus`.
    @Published var status: ShelfStatus?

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
        ShelfItemDrag.origin = nil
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
        panel.onDropTargetChanged = { [weak self] targeted in
            self?.isDropTargeted = targeted
        }
        panel.onDrop = { [weak self] pasteboard in
            self?.receiveDrop(from: pasteboard)
        }
        panel.onDragEnded = { [weak self] operation in
            self?.finishDragOut(operation: operation)
        }
        panel.onArrive = { [weak self] in self?.arrivals += 1 }
        panel.reorderHandler = self
        panel.quickLookProvider = self
        panel.keyCommandHandler = self
    }

    /// Takes a drop: reads it, then lands the items one after another.
    ///
    /// `pendingDropCount` is held up for the whole of it, because reading a
    /// drop is asynchronous — claiming a promised file can take a moment —
    /// and a shelf closed in that window would otherwise be discarded with
    /// everything the drop was about.
    func receiveDrop(from pasteboard: NSPasteboard) {
        // A drop that yields nothing is the one failure a shelf can't show
        // you, so it says what it was handed and what it made of it (PRD Q1).
        let offered = (pasteboard.types ?? []).map(\.rawValue).joined(separator: ", ")
        Log.shelf.info("Drop received, offering [\(offered, privacy: .public)]")
        pendingDropCount += 1
        ShelfDropLoader.loadItems(from: pasteboard) { [weak self] items in
            guard let self else { return }
            guard !items.isEmpty else {
                Log.shelf.warning("Nothing staged from that drop.")
                pendingDropCount -= 1
                return
            }
            Log.shelf.info("Staged \(items.map(\.name).joined(separator: ", "), privacy: .public)")
            // Start every preview now, not when each item comes into view.
            // By the time an item slides in, its picture is usually already
            // resolved — which is what removes the "generic icon, then the
            // real one pops in later" entirely in the common case.
            Task { @MainActor in ThumbnailCache.shared.prewarm(items, displaySize: 50) }
            addInSequence(items)
        }
    }

    /// Adds dropped items one after another rather than all at once.
    ///
    /// They used to go in inside a single runloop turn, so five files dropped
    /// together appeared in the same frame — one lump, rather than a handful
    /// of things arriving. Landing them a beat apart turns that into a
    /// cascade, and lets the shelf give a little under each one.
    ///
    /// Recursive so `pendingDropCount` comes back down exactly once, however
    /// many items there were.
    private func addInSequence(_ remaining: [ShelfItem]) {
        guard let next = remaining.first else {
            pendingDropCount -= 1
            return
        }

        store.add(next)

        let rest = Array(remaining.dropFirst())
        guard !rest.isEmpty else {
            pendingDropCount -= 1
            return
        }

        // A big drop lands together: the stagger is there to make a handful
        // of files feel like a handful, not to make fifty of them slow.
        guard !Motion.isReduced, remaining.count <= Motion.maxStaggeredArrivals else {
            for item in rest {
                store.add(item)
            }
            pendingDropCount -= 1
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.arrivalStagger) { [weak self] in
            self?.addInSequence(rest)
        }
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

    /// Adds whatever is on the clipboard, and says what came of it — a
    /// paste that did nothing used to look exactly like one that hadn't
    /// been noticed.
    func pasteIntoShelf() {
        guard ShelfPaste.isAvailable(on: .general) else {
            showStatus("Nothing on the clipboard to add", kind: .info)
            return
        }
        ShelfDropLoader.loadItems(from: NSPasteboard.general) { [weak self] items in
            guard let self else { return }
            let added = items.filter { self.store.add($0) }.count
            switch (items.isEmpty, added) {
            case (true, _):
                showStatus("Nothing on the clipboard to add", kind: .info)
            case (false, 0):
                showStatus("Already on this shelf", kind: .info)
            default:
                showStatus(added == 1 ? "Added 1 item" : "Added \(added) items")
            }
        }
    }

    /// Empties the shelf — every way of clearing one comes here.
    ///
    /// An open shelf is swept rather than wiped: items leave one after
    /// another from the end back, each shrinking away, and the card closes
    /// up behind them. Everything vanishing in one frame read as the shelf
    /// failing to draw, not as it being emptied. Past the first few the
    /// rest go together; they are mostly off screen anyway.
    func clearContents() {
        let items = store.items
        guard !items.isEmpty else { return }
        selectedItemIDs.removeAll()
        lastSelectedItemID = nil

        guard isExpanded, items.count > 1, !Motion.isReduced else {
            withAnimation(Motion.items) { store.clear() }
            return
        }

        let swept = Array(items.reversed().prefix(Motion.maxStaggeredClears))
        for (step, item) in swept.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(step) * Motion.clearStagger) { [weak self] in
                withAnimation(Motion.items) { self?.store.remove(item) }
            }
        }
        // Only what was here when the clear began: something dropped on
        // the shelf while it was being swept stays.
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(swept.count) * Motion.clearStagger) { [weak self] in
            guard let self else { return }
            withAnimation(Motion.items) {
                for item in items where self.store.items.contains(where: { $0.id == item.id }) {
                    self.store.remove(item)
                }
            }
        }
    }

    func selectAll() {
        selectedItemIDs = Set(store.items.map(\.id))
        lastSelectedItemID = store.items.last?.id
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
