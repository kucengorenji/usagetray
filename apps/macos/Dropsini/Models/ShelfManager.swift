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
        case .lastActive: String(localized: "Add to the last shelf I used")
        case .visible: String(localized: "Add to a shelf that's on screen")
        case .newEachTime: String(localized: "Always start a new shelf")
        }
    }

    var explanation: String {
        switch self {
        case .lastActive: String(localized: "Keeps everything you're collecting together.")
        case .visible: String(localized: "Only joins a shelf you can actually see; otherwise starts one.")
        case .newEachTime: String(localized: "One shelf per drop. Tidy for separate errands, easy to lose track of.")
        }
    }
}

/// How the detail view lays its items out.
enum ShelfViewMode: String {
    case grid
    case list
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
    /// ~/Library/Application Support/Dropsini/shelf.json, so a test that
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
            shelf.dockedEdge = record.dockedEdge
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

    /// Every item on every shelf — what the launch sweep of the staging
    /// directory must leave alone.
    var liveItemIDs: Set<UUID> {
        Set(shelves.flatMap { $0.store.items.map(\.id) })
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

    /// The most recently closed shelf, so it can be brought back.
    ///
    /// The shelf itself rather than a copy of its contents. Closing only hides
    /// a shelf that still holds something, so it is still in `shelves` — and
    /// rebuilding its items on a second shelf left two shelves sharing the
    /// same item IDs, and so the same staged files: removing an item from
    /// either deleted the file out from under the other. Weak, because an
    /// empty shelf is torn down on close (see `discardIfEmpty`).
    private weak var lastClosedShelf: ManagedShelf?

    var canReopenLastClosed: Bool {
        guard let shelf = lastClosedShelf else { return false }
        return !shelf.store.items.isEmpty && shelves.contains { $0 === shelf }
    }

    /// Remembers a shelf as it closes.
    func noteClosing(_ shelf: ManagedShelf) {
        guard !shelf.store.items.isEmpty else { return }
        lastClosedShelf = shelf
        shelf.closedAt = Date()
    }

    /// The last shelf to be closed, made active again for the caller to show.
    @discardableResult
    func reopenLastClosed() -> ManagedShelf? {
        guard canReopenLastClosed, let shelf = lastClosedShelf else { return nil }
        lastClosedShelf = nil
        markActive(shelf)
        return shelf
    }

    // MARK: - Docking

    /// Parks a shelf against an edge, or releases it back to floating.
    func setDock(_ edge: ShelfDock.Edge?, for shelf: ManagedShelf) {
        shelf.dockedEdge = edge
        shelf.isRetracted = false
        if let edge {
            shelf.panel?.dock(to: edge)
        }
        saveAll()
    }

    /// Called when a shelf has just been dragged: snaps it to an edge if it
    /// was let go close enough to one, matching Dropover's "Snap into place".
    func snapIfNearEdge(_ shelf: ManagedShelf) {
        guard let panel = shelf.panel,
              let visibleFrame = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        else {
            return
        }

        guard let edge = ShelfDock.snapTarget(panelFrame: panel.frame, screenFrame: visibleFrame) else {
            // Dragged away from the edge: docking is over.
            if shelf.dockedEdge != nil {
                setDock(nil, for: shelf)
            }
            return
        }
        setDock(edge, for: shelf)
    }

    /// Pulls docked shelves in, and lets one back out when the pointer is on
    /// its strip. Driven by a pointer sample, so the shelf follows the mouse
    /// rather than needing a click.
    func updateRetraction(pointer: NSPoint) {
        for shelf in shelves {
            guard let edge = shelf.dockedEdge, let panel = shelf.panel, panel.isVisible else { continue }

            if shelf.isRetracted {
                guard let strip = panel.retractedFrame(for: edge),
                      ShelfDock.shouldExtend(pointer: pointer, retractedFrame: strip)
                else {
                    continue
                }
                shelf.isRetracted = false
                panel.dock(to: edge)
            } else if !panel.frame.insetBy(dx: -12, dy: -12).contains(pointer) {
                shelf.isRetracted = true
                panel.retract(to: edge)
            }
        }
    }

    /// Hides every shelf that isn't pinned, and discards the ones left empty.
    func closeAll() {
        for shelf in shelves {
            guard !shelf.isPinned else { continue }
            noteClosing(shelf)
            shelf.panel?.hide()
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
            onClose: closeHandler(for: managed),
            onMoveToNewShelf: moveHandler(from: managed),
            onSetDock: { [weak self, weak managed] edge in
                guard let self, let managed else { return }
                setDock(edge, for: managed)
            }
        )
        managed.attach(FloatingPanel(contentView: view, size: ShelfMetrics.windowSize(expanded: false)))
        observe(managed)
        return managed
    }

    /// Closing releases a pin too: otherwise a pinned shelf hidden via its
    /// own close button would become unreachable — `summonShelf()`
    /// deliberately skips pinned shelves.
    private func closeHandler(for managed: ManagedShelf) -> () -> Void {
        { [weak self, weak managed] in
            managed?.isPinned = false
            if let managed {
                self?.noteClosing(managed)
            }
            managed?.panel.hide()
            // Deferred so this shelf's own close button finishes handling
            // its tap before we potentially tear down the view hierarchy it
            // is part of.
            DispatchQueue.main.async {
                guard let managed else { return }
                self?.discardIfEmpty(managed)
            }
        }
    }

    private func moveHandler(from managed: ManagedShelf) -> ([ShelfItem]) -> Void {
        { [weak self, weak managed] moving in
            guard let self, let managed else { return }
            let destination = createShelf()
            for item in moving {
                // Handed over, not removed: `remove` deletes the staged copy,
                // which the item still needs on its new shelf.
                managed.store.detach(item)
                destination.store.add(item)
            }
            markActive(destination)
            destination.panel.show(anchor: NSEvent.mouseLocation, contextual: .beside)
        }
    }

    /// The subscriptions that keep a shelf's panel, selection and saved copy
    /// in step with its contents.
    private func observe(_ managed: ManagedShelf) {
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

        // Pinning gives a shelf a colour if it hasn't got one. Without it,
        // pinning two shelves leaves two identical cards on screen — and
        // telling them apart is the entire reason to pin a second one.
        managed.$isPinned
            .dropFirst()
            .sink { [weak self, weak managed] pinned in
                guard let self, let managed, pinned, !managed.colour.isTinted else { return }
                let taken = shelves.filter { $0 !== managed }.map(\.colour)
                managed.colour = ShelfColour.firstUnused(among: taken)
            }
            .store(in: &managed.cancellables)

        // A rename, a pin, a recolour or a dock is worth keeping too, not
        // just the contents. Only the colour used to be watched, so the rest
        // reached disk only at quit — and a crash or a force-quit lost them.
        Publishers.MergeMany(
            managed.$colour.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            managed.$name.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            managed.$hasCustomName.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            managed.$isPinned.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            managed.$dockedEdge.dropFirst().map { _ in () }.eraseToAnyPublisher()
        )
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

        // The expanded shelf is as tall as what it holds, so its size follows
        // the item count as well as the expand state — adding a fifth item to
        // an open shelf grows it by a row.
        managed.$isExpanded
            .removeDuplicates()
            .map { [weak managed] expanded in
                ShelfMetrics.windowSize(expanded: expanded, itemCount: managed?.store.items.count ?? 0)
            }
            .sink { [weak managed] size in
                managed?.panel.animateResize(to: size)
            }
            .store(in: &managed.cancellables)

        managed.store.$items
            .map(\.count)
            .removeDuplicates()
            .sink { [weak managed] count in
                guard let managed, managed.isExpanded else { return }
                managed.panel.animateResize(to: ShelfMetrics.windowSize(expanded: true, itemCount: count))
            }
            .store(in: &managed.cancellables)
    }
}
