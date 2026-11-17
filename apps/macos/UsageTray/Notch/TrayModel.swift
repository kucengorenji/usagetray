import AppKit
import Observation
import SwiftUI

/// The notch's Tray (`v1-notch.md` D13): one permanent list of items that
/// survives restarts, kept apart from the shake shelves.
///
/// It is a `ShelfStore` of its own rather than a `ManagedShelf`, because a
/// managed shelf is a floating panel with a lifecycle — shown, hidden,
/// discarded when empty, listed in the menu bar — and the Tray has none of
/// that. Items are staged exactly as on a shelf, so everything that acts on
/// a shelf item works here too.
@Observable
final class TrayModel {
    /// Stands in for a shelf ID in `ShelfItemDrag.origin`, so a drag out of
    /// the Tray dropped back on it is recognised as going nowhere.
    let id = UUID()
    let store: ShelfStore
    var selectedIDs: Set<ShelfItem.ID> = []
    /// The anchor for Shift-click range selection.
    var lastSelectedID: ShelfItem.ID?
    /// The toast along the bottom of the open Tray, if any.
    private(set) var status: ShelfStatus?
    /// A drop is being read right now.
    private(set) var isReceiving = false
    /// The AirDrop zone's frame in the panel's SwiftUI (top-left) space, or
    /// nil while it isn't on screen. Read only by AppKit drag handlers, so
    /// ignoring observation prevents 120 fps view invalidations during slide transitions.
    @ObservationIgnored var airDropZoneFrame: CGRect?
    /// A drag is over the AirDrop zone.
    var airDropTargeted = false

    /// Items whose drag out asked for a move: they leave once something
    /// has accepted the drop, never before (see `ManagedShelf.finishDragOut`).
    @ObservationIgnored private var itemsToRemoveAfterDragOut: Set<ShelfItem.ID> = []

    /// Where share sheets and the Markup editor hang from.
    @ObservationIgnored weak var anchorWindow: NSWindow?
    /// Lifts items onto a new shake shelf — wired by `AppDelegate`, which
    /// owns the shelves.
    @ObservationIgnored var onMoveToNewShelf: (([ShelfItem]) -> Void)?

    init(store: ShelfStore) {
        self.store = store
    }

    // MARK: - Arriving

    /// Reads a drop on the open Tray, or on the closed notch.
    func receiveDrop(from pasteboard: NSPasteboard) {
        if let origin = ShelfItemDrag.origin, origin.shelfID == id {
            // The Tray's own items, let go back over it: nothing arrives,
            // and a move that ends here hasn't moved them anywhere.
            itemsToRemoveAfterDragOut.removeAll()
            return
        }
        isReceiving = true
        ShelfDropLoader.loadItems(from: pasteboard) { [weak self] items in
            guard let self else { return }
            isReceiving = false
            add(items)
        }
    }

    func add(_ items: [ShelfItem]) {
        guard !items.isEmpty else { return }
        Task { @MainActor in ThumbnailCache.shared.prewarm(items, displaySize: 74) }
        let added = withAnimation(Motion.items) { items.filter { store.add($0) }.count }
        switch added {
        case 0: showStatus("Already in the Tray", kind: .info)
        case 1: showStatus("Added 1 item")
        default: showStatus("Added \(added) items")
        }
    }

    /// Hands a drop straight to AirDrop: whatever was dropped on the AirDrop
    /// zone goes to the share sheet, and stays out of the Tray.
    func airDrop(from pasteboard: NSPasteboard) {
        ShelfDropLoader.loadItems(from: pasteboard) { [weak self] items in
            self?.airDrop(items.compactMap(\.resolvedURL))
        }
    }

    func airDrop(_ urls: [URL]) {
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop) else {
            showStatus("Nothing AirDrop can send", kind: .info)
            return
        }
        guard service.canPerform(withItems: urls) else {
            showStatus("AirDrop isn't available right now", kind: .failure)
            return
        }
        service.perform(withItems: urls)
    }

    // MARK: - Toasts

    func showStatus(_ message: LocalizedStringResource, kind: ShelfStatus.Kind = .success) {
        let status = ShelfStatus(message: String(localized: message), kind: kind)
        withAnimation(Motion.snappy) { self.status = status }
        DispatchQueue.main.asyncAfter(deadline: .now() + ShelfStatus.duration) { [weak self] in
            guard let self, self.status?.id == status.id else { return }
            withAnimation(Motion.snappy) { self.status = nil }
        }
    }

    // MARK: - Selection

    func select(_ item: ShelfItem, _ action: SelectionAction) {
        let items = store.items
        switch action {
        case .replace:
            selectedIDs = [item.id]
            lastSelectedID = item.id
        case .toggle:
            if selectedIDs.contains(item.id) {
                selectedIDs.remove(item.id)
            } else {
                selectedIDs.insert(item.id)
                lastSelectedID = item.id
            }
        case .extendRange:
            guard let anchor = lastSelectedID,
                  let from = items.firstIndex(where: { $0.id == anchor }),
                  let to = items.firstIndex(where: { $0.id == item.id })
            else {
                selectedIDs = [item.id]
                lastSelectedID = item.id
                return
            }
            selectedIDs = Set(items[min(from, to) ... max(from, to)].map(\.id))
        }
    }

    /// The selection if `item` is part of one, otherwise just `item`.
    private func targets(for item: ShelfItem) -> [ShelfItem] {
        guard selectedIDs.count > 1, selectedIDs.contains(item.id) else { return [item] }
        return store.items.filter { selectedIDs.contains($0.id) }
    }

    func clear() {
        selectedIDs.removeAll()
        withAnimation(Motion.items) { store.clear() }
    }

    // MARK: - Item actions

    func callbacks(for item: ShelfItem) -> ShelfItemCallbacks {
        ShelfItemCallbacks(
            onSelect: { [weak self] action in self?.select(item, action) },
            onDelete: { [weak self] in self?.remove([item]) },
            onDeleteSelection: { [weak self] in
                guard let self else { return }
                remove(targets(for: item))
            },
            onRename: { [weak self] name in self?.store.rename(item, to: name) },
            onMoveToFolder: { [weak self] in self?.moveToFolder(item) },
            onMoveToNewShelf: { [weak self] in
                guard let self else { return }
                let moving = targets(for: item)
                for each in moving {
                    store.detach(each)
                }
                selectedIDs.subtract(moving.map(\.id))
                onMoveToNewShelf?(moving)
            },
            onShare: { [weak self] in self?.share(item) },
            onOCR: { [weak self] text in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                self?.showStatus("Text extracted & copied!")
            },
            onConvertImage: { [weak self] format in
                guard let self else { return }
                guard let converted = InstantActionsService.convert(item, to: format) else {
                    showStatus("Couldn't convert that one", kind: .failure)
                    return
                }
                store.add(ShelfItem(url: converted))
                showStatus("Converted to \(format.displayName)")
            },
            onCopyAsPlainText: { [weak self] in
                guard let text = InstantActionsService.plainText(from: item) else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                self?.showStatus("Copied as plain text")
            },
            onDragStarted: { [weak self] in
                guard let self else { return }
                let carried = targets(for: item).map(\.id)
                ShelfItemDrag.origin = (id, carried)
                // Copy or move, by the same preference (and ⌘) as a shelf.
                if DragOutOperation.current() == .move {
                    itemsToRemoveAfterDragOut.formUnion(carried)
                }
                // ⇧ means "keep the shelf open" on a shake shelf; dragging
                // out of the Tray must not summon one either.
                CursorShakeDetector.shared.isDraggingFromOwnShelf = true
            },
            onResizeImage: { [weak self] preset in self?.resize(item, to: preset) },
            onMarkup: { [weak self] in self?.markup(item) }
        )
    }

    /// A drag out of the Tray ended. Only a drop something accepted takes
    /// moved items off it, and they leave by `detach`: the destination may
    /// still be reading the staged file, and the launch sweep reclaims it.
    func finishDragOut(operation: NSDragOperation) {
        let moved = itemsToRemoveAfterDragOut
        itemsToRemoveAfterDragOut.removeAll()
        guard !operation.isEmpty, !moved.isEmpty else { return }
        withAnimation(Motion.items) {
            for item in store.items where moved.contains(item.id) {
                store.detach(item)
            }
        }
        selectedIDs.subtract(moved)
    }

    private func remove(_ items: [ShelfItem]) {
        withAnimation(Motion.items) {
            for item in items {
                store.remove(item)
            }
        }
        selectedIDs.subtract(items.map(\.id))
    }

    private func share(_ item: ShelfItem) {
        guard let url = item.resolvedURL, let view = anchorWindow?.contentView else { return }
        NSSharingServicePicker(items: [url]).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    private func resize(_ item: ShelfItem, to preset: ImageResize) {
        switch ImageEditing.resize(item, to: preset) {
        case let .success(url):
            store.add(ShelfItem(url: url))
            let size = ImageDimensions.pixelSize(at: url).map(ImageDimensions.description(of:)) ?? preset.suffix
            showStatus("Resized to \(size)")
        case .failure(.alreadySmaller):
            showStatus("Already smaller than that", kind: .info)
        case .failure:
            showStatus("Couldn't resize that one", kind: .failure)
        }
    }

    private func markup(_ item: ShelfItem) {
        guard let url = item.resolvedURL,
              ImageMarkup.edit(url, in: anchorWindow, completion: { [weak self] edited in
                  self?.store.add(ShelfItem(url: edited))
                  self?.showStatus("Added the marked-up copy")
              })
        else {
            showStatus("Markup isn't available for that one", kind: .failure)
            return
        }
    }

    /// Moves the staged file out to a folder and off the Tray. The staged
    /// copy specifically, never the original — see `ShelfView.moveToFolder`.
    private func moveToFolder(_ item: ShelfItem) {
        guard item.type == .file || item.type == .image else { return }
        guard let source = store.items.first(where: { $0.id == item.id })?.stagedURL else {
            showStatus("Still copying — try again in a moment", kind: .info)
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Move Here")
        panel.begin { [weak self] response in
            guard let self, response == .OK, let folder = panel.url else { return }
            let destination = ShelfView.uniqueDestination(forFilename: source.lastPathComponent, in: folder)
            do {
                try FileManager.default.moveItem(at: source, to: destination)
                store.remove(item)
                showStatus("Moved to \(folder.lastPathComponent)")
            } catch {
                showStatus("Move failed: \(error.localizedDescription)", kind: .failure)
            }
        }
    }
}

// MARK: - Keyboard and Quick Look

/// The same commands a shelf answers, so the open Tray works from the
/// keyboard the way a shelf does: ⌘C ⌘V ⌘A ⌘⌫, ← →, and Space.
extension TrayModel: ShelfKeyCommandHandling, QuickLookProviding {
    func copyContents() {
        let selected = store.items.filter { selectedIDs.contains($0.id) }
        let items = selected.isEmpty ? store.items : selected
        guard !items.isEmpty else { return }
        InstantActionsService.shared.copyToPasteboard(items: items)
        showStatus(items.count == 1 ? "Copied 1 item" : "Copied \(items.count) items")
    }

    func pasteIntoShelf() {
        guard ShelfPaste.isAvailable(on: .general) else {
            showStatus("Nothing on the clipboard to add", kind: .info)
            return
        }
        ShelfDropLoader.loadItems(from: NSPasteboard.general) { [weak self] items in
            self?.add(items)
        }
    }

    func clearContents() {
        clear()
    }

    func moveSelection(by offset: Int) {
        let items = store.items
        guard !items.isEmpty else { return }
        let current = lastSelectedID.flatMap { id in items.firstIndex { $0.id == id } }
        let next = current.map { QuickLookNavigation.index(from: $0, offset: offset, count: items.count) }
            ?? (offset > 0 ? 0 : items.count - 1)
        lastSelectedID = items[next].id
        selectedIDs = [items[next].id]
    }

    func selectAll() {
        selectedIDs = Set(store.items.map(\.id))
        lastSelectedID = store.items.last?.id
    }

    var quickLookURLs: [URL] {
        store.items.compactMap(\.resolvedURL)
    }

    var quickLookSelectedIndex: Int {
        let previewable = store.items.filter { $0.resolvedURL != nil }
        return lastSelectedID.flatMap { id in previewable.firstIndex { $0.id == id } } ?? 0
    }

    func selectPreviewItem(at index: Int) {
        let previewable = store.items.filter { $0.resolvedURL != nil }
        guard previewable.indices.contains(index) else { return }
        lastSelectedID = previewable[index].id
        selectedIDs = [previewable[index].id]
    }
}
