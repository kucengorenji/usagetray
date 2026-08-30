import SwiftUI
import UniformTypeIdentifiers

/// The shelf itself: a card that switches between its collapsed and expanded
/// states, owns the selection, and runs every action that touches the store.
///
/// Both states share this one drop target and this one card treatment, so
/// dropping onto a shelf behaves identically whichever way it's being shown.
struct ShelfView: View {
    // Two separate ObservedObjects on purpose: `shelf` drives the header and
    // selection, `store` drives the item list. A single @ObservedObject only
    // re-renders on *its own* objectWillChange, so subscribing to just
    // `shelf` would miss every change to `shelf.store.items`.
    @ObservedObject var shelf: ManagedShelf
    @ObservedObject var store: ShelfStore
    var onClose: () -> Void
    /// Owned by `ShelfManager`, which is the only thing that can make a
    /// shelf — the view shouldn't know how.
    var onMoveToNewShelf: ([ShelfItem]) -> Void
    /// Also `ShelfManager`'s to do — it owns where shelves sit.
    var onSetDock: (ShelfDock.Edge?) -> Void

    @State private var isDropTargeted = false
    @State private var statusMessage: String?
    @State private var isEditingName = false
    /// Driven by `noteCatch()` — the shelf's give as an item lands.
    @State private var catchScale: CGFloat = 1

    init(
        shelf: ManagedShelf,
        onClose: @escaping () -> Void,
        onMoveToNewShelf: @escaping ([ShelfItem]) -> Void = { _ in },
        onSetDock: @escaping (ShelfDock.Edge?) -> Void = { _ in }
    ) {
        self.shelf = shelf
        store = shelf.store
        self.onClose = onClose
        self.onMoveToNewShelf = onMoveToNewShelf
        self.onSetDock = onSetDock
    }

    var items: [ShelfItem] {
        store.items
    }

    /// The shelf's pose across a whole drop: lifted to meet the drag, held
    /// there while the drop is still being read, then giving under each item
    /// as it lands and settling.
    ///
    /// Holding the lift is what joins the two halves. Loading is
    /// asynchronous, so releasing used to drop the card back to rest before
    /// the items existed — and the give then read as an unrelated bounce
    /// some time later rather than as the shelf catching what you threw.
    private var dropScale: CGFloat {
        if isDropTargeted || shelf.hasDropInFlight {
            return 1.025
        }
        return catchScale
    }

    /// Resting shadow, deeper while a drag is over the shelf. A shelf that
    /// floats above the desktop should read as floating even when nothing is
    /// happening to it.
    private var shadowOpacity: Double {
        isDropTargeted ? 0.28 : 0.16
    }

    private var shadowRadius: CGFloat {
        isDropTargeted ? 20 : 11
    }

    private var shadowOffset: CGFloat {
        isDropTargeted ? 8 : 4
    }

    /// A drop in progress always wins the border — it is momentary and it
    /// is feedback. The shelf's own colour holds it the rest of the time.
    private var borderColour: Color {
        if isDropTargeted { return .accentColor }
        return shelf.colour.isTinted ? shelf.colour.tint : Color.primary.opacity(0.08)
    }

    private var borderWidth: CGFloat {
        if isDropTargeted { return 2 }
        return shelf.colour.isTinted ? 2 : 1
    }

    private var cornerRadius: CGFloat {
        ShelfMetrics.cornerRadius(expanded: shelf.isExpanded)
    }

    /// Everything about the card's shape, gathered into one value.
    ///
    /// Corner radius, border colour, border width, shadow and lift each used
    /// to animate off their own trigger on their own curve — so expanding
    /// popped the corners part-way through the resize, and a drag arriving
    /// recoloured the border before the lift caught up. They are one shape
    /// changing, so they animate as one.
    private var cardGeometry: String {
        "\(shelf.isExpanded)-\(shelf.colour.rawValue)-\(isDropTargeted)"
    }

    var body: some View {
        Group {
            if shelf.isExpanded {
                ShelfDetailView(
                    shelf: shelf,
                    items: items,
                    isDropTargeted: isDropTargeted,
                    actions: actions,
                    isEditingName: $isEditingName,
                    callbacks: callbacks(for:)
                )
                .transition(.opacity)
            } else {
                ShelfCollapsedView(
                    shelf: shelf,
                    items: items,
                    isDropTargeted: isDropTargeted,
                    actions: actions,
                    onCloseOrClear: closeOrClear,
                    // Dragging the whole shelf exports a zip of its contents,
                    // so it always copies — "move" there would mean emptying
                    // the shelf, which isn't what that gesture means.
                    onDragStarted: noteDragStarted
                )
                .transition(.opacity)
            }
        }
        // The two states are different layouts of the same shelf, so they
        // dissolve into each other while the card resizes around them. A cut
        // makes it read as one shelf being replaced by another.
        .animation(Motion.smooth, value: shelf.isExpanded)
        // Fills whatever the window gives it, rather than declaring its own
        // size. The window is the single thing that animates between the
        // collapsed and expanded sizes; the card follows it exactly. Two
        // systems animating the same dimension on different curves is what
        // made expanding look like the content sliding inside its frame.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(VisualEffectBackground(cornerRadius: cornerRadius))
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        // A hairline of light along the top edge, the way a real pane of
        // glass catches it. Without it the card's edge dissolves into
        // whatever is behind it.
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.28), Color.white.opacity(0.04)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.5
                )
                .blendMode(.plusLighter)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(borderColour, lineWidth: borderWidth)
        )
        // The border is the shelf's answer to "will this land here?", so it
        // has to arrive quickly — but snapping between two colours mid-drag
        // reads as a flicker rather than as feedback.
        // The card lifts to meet a drag rather than only changing colour —
        // a target that rises is an invitation; a border that changes hue is
        // a status light.
        .scaleEffect(dropScale)
        // The shelf's shadow, drawn here rather than by AppKit: it can be
        // animated, it costs nothing per frame, and it has somewhere to go
        // now that the window reserves a margin for it.
        .shadow(color: .black.opacity(shadowOpacity), radius: shadowRadius, y: shadowOffset)
        // The margin the shadow and the lift live in. Without it both were
        // drawn and then clipped away by the window bounds.
        .padding(ShelfMetrics.shadowPadding)
        .animation(Motion.smooth, value: cardGeometry)
        .animation(Motion.settle, value: shelf.hasDropInFlight)
        .overlay(alignment: .bottom) {
            if let statusMessage {
                statusToast(statusMessage)
            } else if shelf.isReceivingDrop {
                receivingIndicator
            }
        }
        .animation(Motion.smooth, value: shelf.isReceivingDrop)
        // Drag & Drop receiver — shared by both states.
        .onDrop(of: [.fileURL, .url, .plainText, .image], isTargeted: $isDropTargeted) { providers in
            handleIncomingDrop(providers: providers)
            return true
        }
        // No animation on `isExpanded` here on purpose: the window animates
        // its own frame and the card fills it, so animating the same change
        // a second time in SwiftUI just adds a competing curve.
        // Esc is handled by FloatingPanel.cancelOperation(_:); clicking
        // outside the panel is handled by AppDelegate's click-outside monitor.
    }

    /// Shown while a drop is still being read. Loading is asynchronous, and
    /// the gap between letting go and the items appearing used to be silent
    /// — which is exactly the moment a drop feels like it missed.
    private var receivingIndicator: some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.small)
            Text("Adding…")
                .font(.system(size: 11))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(.thickMaterial))
        .padding(.bottom, 10)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func statusToast(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.green)
            Text(message)
                .font(.system(size: 11))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(.thickMaterial))
        .padding(.bottom, 10)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: - Wiring

    private var actions: ShelfActions {
        ShelfActions(
            onRenameShelf: {
                shelf.isExpanded = true // the name is only shown (and editable) in the detail header
                isEditingName = true
                shelf.hasCustomName = true
            },
            onSetColour: { shelf.colour = $0 },
            onSetDock: onSetDock,
            onCopyAll: copyAllItems,
            onCompress: compressToZip,
            onClear: { store.clear() },
            onClose: onClose
        )
    }

    private func callbacks(for item: ShelfItem) -> ShelfItemCallbacks {
        ShelfItemCallbacks(
            onSelect: { action in handleSelection(of: item, action: action) },
            onDelete: { store.remove(item) },
            onDeleteSelection: { deleteSelectionOrJust(item) },
            onRename: { newName in store.rename(item, to: newName) },
            onMoveToFolder: { moveToFolder(item) },
            onMoveToNewShelf: { moveToNewShelf(item) },
            onShare: { share(item) },
            onOCR: { text in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                showStatus("Text extracted & copied!")
            },
            onConvertImage: { format in convertImage(item, to: format) },
            onCopyAsPlainText: { copyAsPlainText(item) },
            onDragStarted: { noteDragStarted(of: item) }
        )
    }

    /// Dropover's Tip #10: dragging items out normally gets the shelf out of
    /// the way afterwards, unless Shift is held — useful for dropping the
    /// same items in several places. The hiding itself happens on mouse up,
    /// in AppDelegate: ordering the panel out here, mid-drag, would pull the
    /// rug out from under the drag session that just started.
    /// Records that this item's drag asked for a move. Acted on in
    /// `AppDelegate` when the mouse comes up — removing it here, mid-drag,
    /// would pull the file out from under the drag session carrying it.
    private func noteDragStarted(of item: ShelfItem) {
        noteDragStarted()
        guard DragOutOperation.current() == .move else { return }
        shelf.itemsToRemoveAfterDragOut.insert(item.id)
    }

    private func noteDragStarted() {
        shelf.hidesAfterDragOut = !NSEvent.modifierFlags.contains(.shift)
        // Tells the modifier trigger to sit this drag out: a modifier held
        // while dragging *out of* a shelf already means something (⇧ keeps
        // the shelf open), and must not also summon a second one.
        CursorShakeDetector.shared.isDraggingFromOwnShelf = true
    }

    /// ⌥-click empties the shelf and keeps it open (Tip #13); a plain click
    /// closes it.
    private func closeOrClear() {
        guard NSEvent.modifierFlags.contains(.option), !items.isEmpty else {
            onClose()
            return
        }
        store.clear()
        showStatus("Shelf emptied")
    }

    /// Loading the providers is asynchronous, so the shelf is briefly still
    /// empty after a drop has landed on it. `pendingDropCount` marks that
    /// window so closing the shelf in the middle of it doesn't discard the
    /// shelf — and with it everything that was just dropped.
    private func handleIncomingDrop(providers: [NSItemProvider]) {
        shelf.pendingDropCount += 1
        ShelfDropLoader.loadItems(from: providers) { items in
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
            shelf.pendingDropCount -= 1
            return
        }

        store.add(next)
        noteCatch()

        let rest = Array(remaining.dropFirst())
        guard !rest.isEmpty else {
            shelf.pendingDropCount -= 1
            return
        }

        // A big drop lands together: the stagger is there to make a handful
        // of files feel like a handful, not to make fifty of them slow.
        guard !Motion.isReduced, remaining.count <= Motion.maxStaggeredArrivals else {
            for item in rest {
                store.add(item)
            }
            shelf.pendingDropCount -= 1
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.arrivalStagger) {
            addInSequence(rest)
        }
    }

    /// The shelf giving under something landing on it, then settling.
    ///
    /// Set outside the animation and released inside it, so the give is
    /// instant and only the recovery is animated — a squash that eases *in*
    /// reads as the shelf deflating rather than as catching.
    private func noteCatch() {
        guard !Motion.isReduced else { return }
        catchScale = Motion.catchSquash
        withAnimation(Motion.settle) {
            catchScale = 1
        }
    }

    /// Cmd/Shift-click semantics, matching Finder: plain click replaces the
    /// selection with just this item; Cmd-click toggles it without touching
    /// the rest; Shift-click selects the contiguous range from the last
    /// explicitly-clicked item (the "anchor") to this one.
    private func handleSelection(of item: ShelfItem, action: SelectionAction) {
        switch action {
        case .replace:
            shelf.selectedItemIDs = [item.id]
            shelf.lastSelectedItemID = item.id

        case .toggle:
            if shelf.selectedItemIDs.contains(item.id) {
                shelf.selectedItemIDs.remove(item.id)
            } else {
                shelf.selectedItemIDs.insert(item.id)
                shelf.lastSelectedItemID = item.id
            }

        case .extendRange:
            guard let anchorID = shelf.lastSelectedItemID,
                  let anchorIndex = items.firstIndex(where: { $0.id == anchorID }),
                  let targetIndex = items.firstIndex(where: { $0.id == item.id })
            else {
                shelf.selectedItemIDs = [item.id]
                shelf.lastSelectedItemID = item.id
                return
            }
            let range = anchorIndex <= targetIndex ? anchorIndex ... targetIndex : targetIndex ... anchorIndex
            shelf.selectedItemIDs = Set(items[range].map(\.id))
        }
    }

    /// If `item` is part of a multi-item selection, removes the whole
    /// selection; otherwise just removes `item`.
    private func deleteSelectionOrJust(_ item: ShelfItem) {
        if shelf.selectedItemIDs.count > 1 && shelf.selectedItemIDs.contains(item.id) {
            for selectedItem in items where shelf.selectedItemIDs.contains(selectedItem.id) {
                store.remove(selectedItem)
            }
            shelf.selectedItemIDs.removeAll()
        } else {
            store.remove(item)
        }
    }

    /// Shows the standard macOS share sheet (Mail, Messages, AirDrop, and
    /// whatever else is installed) for this item.
    ///
    /// Anchors to *this shelf's* panel rather than `NSApp.keyWindow`: the
    /// panel is a `.nonactivatingPanel`, so it usually isn't key at all and
    /// that lookup returned nil — the guard failed and Share… silently did
    /// nothing.
    private func share(_ item: ShelfItem) {
        guard let url = item.resolvedURL, let anchorView = shelf.panel?.contentView else { return }
        let picker = NSSharingServicePicker(items: [url])
        picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
    }

    private func copyAllItems() {
        InstantActionsService.shared.copyToPasteboard(items: items)
        showStatus("Copied \(items.count) items!")
    }

    private func compressToZip() {
        // InstantActionsService guarantees this callback lands on the main
        // thread, so no extra DispatchQueue.main.async wrapping is needed.
        InstantActionsService.shared.compressToZip(items: items) { result in
            switch result {
            case let .success(zipURL):
                store.add(ShelfItem(url: zipURL))
                showStatus("Created \(zipURL.lastPathComponent)")
            case let .failure(error):
                showStatus("Compression error: \(error.localizedDescription)")
            }
        }
    }

    func showStatus(_ message: String) {
        withAnimation {
            statusMessage = message
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            withAnimation {
                statusMessage = nil
            }
        }
    }
}
