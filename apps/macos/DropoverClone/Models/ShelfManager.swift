import AppKit
import Combine
import SwiftUI

/// Where a drop that isn't aimed at an existing shelf should land.
///
/// Dropover offers exactly these three, which settles an argument this
/// project had: the original code created a new shelf on every drop, which
/// scattered items across shelves nobody could find again (fixed in T5.6).
/// Reuse is the right default — and the other two are still worth offering.
enum DropDestination: String, CaseIterable, Identifiable {
    /// The shelf last summoned or dropped onto. The default.
    case lastActive
    /// A shelf that is currently on screen, if there is one.
    case visible
    /// Always a brand-new shelf.
    case newEachTime

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .lastActive: "Add to the last shelf I used"
        case .visible: "Add to a shelf that's on screen"
        case .newEachTime: "Always start a new shelf"
        }
    }

    var explanation: String {
        switch self {
        case .lastActive: "Keeps everything you're collecting together."
        case .visible: "Only joins a shelf you can actually see; otherwise starts one."
        case .newEachTime: "One shelf per drop. Tidy for separate errands, easy to lose track of."
        }
    }
}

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
    /// What this shelf is tinted, so several open at once can be told apart
    /// from across the screen and in the menu bar list.
    @Published var colour: ShelfColour = .default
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
    var pendingDropCount = 0
    /// Set when a drag out of this shelf starts without Shift held, and
    /// acted on by `AppDelegate` when the mouse comes back up (Dropover's
    /// Tip #10: hold Shift to keep the shelf around after dragging out).
    /// Deliberately not `@Published` — it's a one-shot handoff between two
    /// event handlers, not view state.
    var hidesAfterDragOut: Bool = false
    /// Items whose drag out asked for a move — removed once the mouse comes
    /// back up, never before, since ordering them away mid-drag would cancel
    /// the drag session carrying them.
    var itemsToRemoveAfterDragOut: Set<ShelfItem.ID> = []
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
    fileprivate var cancellables: Set<AnyCancellable> = []

    init(name: String, store: ShelfStore) {
        self.name = name
        self.store = store
    }

    fileprivate func attach(_ panel: FloatingPanel<ShelfView>) {
        self.panel = panel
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
    fileprivate func teardown() {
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

    /// Where the default shelf persists to. Injectable purely so tests can
    /// pass `nil`: the shared service writes to the *real*
    /// ~/Library/Application Support/DropoverClone/shelf.json, so a test that
    /// built a default shelf was reading — and overwriting — whatever the
    /// user actually had on their shelf.
    private let persistence: ShelfPersistenceService?

    init(persistence: ShelfPersistenceService? = .shared) {
        self.persistence = persistence
    }

    /// The shelf the user last summoned or dropped onto.
    ///
    /// Without this, the three ways of asking for a shelf disagreed about
    /// which one they meant: the hotkey and the menu bar item always opened
    /// `shelves.first`, shake opened the most recent unpinned one, and a
    /// drop onto the menu bar icon or the notch created a brand-new one. So
    /// dropping files onto the menu bar icon put them on a new shelf, and
    /// clicking that same icon afterwards opened the *default* shelf —
    /// empty. The dropped files were on a hidden shelf that no gesture
    /// reliably reached, which read as the drop having been lost.
    private(set) var activeShelf: ManagedShelf?

    /// What "show me my shelf" should open: whatever was last used, falling
    /// back to the default. Every entry point goes through this, so they
    /// can't drift apart again.
    var shelfToReopen: ManagedShelf? {
        activeShelf ?? defaultShelf
    }

    /// Records a shelf as the one the user is currently working with. Called
    /// wherever a shelf is summoned or dropped onto.
    func markActive(_ shelf: ManagedShelf) {
        activeShelf = shelf
    }

    @discardableResult
    func createDefaultShelf() -> ManagedShelf {
        let shelf = makeShelf(name: "Shelf", persistent: true)
        shelves.append(shelf)
        markActive(shelf)
        return shelf
    }

    /// Brings back every shelf that was open at quit.
    ///
    /// Returns whether anything was restored, so the caller knows whether it
    /// still needs to create an empty starting shelf.
    @discardableResult
    func restoreShelves() -> Bool {
        let saved = persistence?.loadShelves() ?? []
        guard !saved.isEmpty else { return false }

        for record in saved {
            let shelf = makeShelf(name: record.name, persistent: false)
            shelf.hasCustomName = record.hasCustomName
            shelf.isPinned = record.isPinned
            if let colourName = record.colourName, let colour = ShelfColour(rawValue: colourName) {
                shelf.colour = colour
            }
            for item in record.items {
                shelf.store.add(item)
            }
            shelves.append(shelf)
            // Numbering has to clear whatever came back, or the next new
            // shelf collides with a restored one.
            if let number = Int(record.name.split(separator: " ").last ?? ""), number >= nextShelfNumber {
                nextShelfNumber = number + 1
            }
        }
        if let first = shelves.first {
            markActive(first)
        }
        Log.shelf.info("Restored \(saved.count, privacy: .public) shelf/shelves.")
        return true
    }

    /// Writes every shelf out. Called on quit and whenever a shelf changes.
    func saveAll() {
        persistence?.saveShelves(shelves.filter { !$0.store.items.isEmpty }.map(\.persisted))
    }

    /// The shake/hotkey entry point: reuses the most recently created shelf
    /// that isn't pinned, or creates a new one if every existing shelf is
    /// currently pinned.
    func summonShelf() -> ManagedShelf {
        if let existing = shelves.last(where: { !$0.isPinned }) {
            markActive(existing)
            return existing
        }
        return createShelf()
    }

    /// The shelf a drop that isn't aimed at an existing one should land on,
    /// per the user's chosen `DropDestination`.
    func shelfForDrop(destination: DropDestination = AppPreferences.dropDestination) -> ManagedShelf {
        switch destination {
        case .newEachTime:
            return createShelf()
        case .visible:
            if let onScreen = shelves.last(where: { !$0.isPinned && ($0.panel?.isVisible ?? false) }) {
                markActive(onScreen)
                return onScreen
            }
            return createShelf()
        case .lastActive:
            return summonShelf()
        }
    }

    /// A brand-new, session-only shelf.
    ///
    /// Only reached through `summonShelf()` now — when every existing shelf
    /// is pinned. The menu bar and notch drop targets used to call this
    /// directly, on the reasoning that dropping there means "collect this
    /// somewhere new"; in practice that started a shelf per drop and
    /// scattered items across shelves nobody could find again.
    @discardableResult
    func createShelf() -> ManagedShelf {
        let shelf = makeShelf(name: "Shelf \(nextShelfNumber)", persistent: false)
        nextShelfNumber += 1
        shelves.append(shelf)
        markActive(shelf)
        return shelf
    }

    /// The default shelf specifically — what the hotkey and menu bar item
    /// target, so there's always one predictable shortcut destination
    /// regardless of how many extra shelves shake has spun up.
    var defaultShelf: ManagedShelf? {
        shelves.first
    }

    /// What the most recently closed shelf held, so it can be brought back.
    ///
    /// Contents rather than the shelf object: a closed empty shelf is torn
    /// down outright (see `discardIfEmpty`), so there may be nothing left to
    /// reopen — but what was on it is still worth having.
    private(set) var lastClosedContents: [ShelfItem] = []

    var canReopenLastClosed: Bool {
        !lastClosedContents.isEmpty
    }

    /// Remembers a shelf's contents as it closes.
    func noteClosing(_ shelf: ManagedShelf) {
        guard !shelf.store.items.isEmpty else { return }
        lastClosedContents = shelf.store.items
    }

    /// Brings back what was on the last shelf to be closed.
    @discardableResult
    func reopenLastClosed() -> ManagedShelf? {
        guard !lastClosedContents.isEmpty else { return nil }
        let shelf = createShelf()
        for item in lastClosedContents {
            shelf.store.add(item)
        }
        lastClosedContents = []
        markActive(shelf)
        return shelf
    }

    /// Hides every shelf that isn't pinned, and discards the ones left empty.
    func closeAll() {
        for shelf in shelves {
            guard !shelf.isPinned else { continue }
            noteClosing(shelf)
            shelf.panel?.orderOut(nil)
        }
        for shelf in shelves {
            discardIfEmpty(shelf)
        }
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
        // A drop that hasn't finished loading yet leaves the store empty
        // while very much not being an empty shelf — discarding here would
        // throw away everything that drop was about.
        guard shelf.pendingDropCount == 0 else { return }
        guard let index = shelves.firstIndex(where: { $0 === shelf }) else { return }
        shelves.remove(at: index)
        if activeShelf === shelf {
            activeShelf = nil
        }
        shelf.teardown()
    }

    private func makeShelf(name: String, persistent: Bool) -> ManagedShelf {
        // No store-level persistence any more: every shelf is written out
        // together by `saveAll`, so one shelf writing its own file while the
        // manager writes all of them would be two sources of truth.
        _ = persistent
        let store = ShelfStore(persistence: nil)
        let managed = ManagedShelf(name: name, store: store)

        let view = ShelfView(
            shelf: managed,
            onClose: { [weak self, weak managed] in
                // Closing releases a pin too: otherwise a pinned shelf
                // hidden via its own close button would become unreachable
                // (summonShelf() deliberately skips pinned shelves, and
                // there's no separate shelf switcher to bring it back).
                managed?.isPinned = false
                if let managed {
                    self?.noteClosing(managed)
                }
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
        // Saving follows the contents. Writes are async and atomic, and a
        // drop adds items one at a time, so this is debounced rather than
        // once per item.
        managed.store.$items
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.saveAll()
            }
            .store(in: &managed.cancellables)

        // A rename or a recolour is worth keeping too, not just the contents.
        managed.$colour
            .dropFirst()
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.saveAll()
            }
            .store(in: &managed.cancellables)

        // Removing an item left its id behind in the selection: only the
        // multi-select branch of the delete path cleared anything, so the
        // hover ✕ left the detail header counting rows that no longer exist.
        managed.store.$items
            .sink { [weak managed] items in
                guard let managed else { return }
                let liveIDs = Set(items.map(\.id))
                if !managed.selectedItemIDs.isSubset(of: liveIDs) {
                    managed.selectedItemIDs.formIntersection(liveIDs)
                }
                if let lastSelected = managed.lastSelectedItemID, !liveIDs.contains(lastSelected) {
                    managed.lastSelectedItemID = nil
                }
            }
            .store(in: &managed.cancellables)

        managed.$isExpanded
            .removeDuplicates()
            .sink { [weak managed] expanded in
                managed?.panel.animateResize(to: ShelfMetrics.size(expanded: expanded))
            }
            .store(in: &managed.cancellables)

        return managed
    }
}
