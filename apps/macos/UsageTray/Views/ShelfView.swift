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

    @State private var isEditingName = false
    @AppStorage(VisualEffectBackground.preferenceKey) private var prefersLiquidGlass = true

    /// Liquid Glass on a system that has it, unless Settings turned it off.
    private var isLiquidGlass: Bool {
        prefersLiquidGlass && VisualEffectBackground.liquidGlassAvailable
    }

    init(
        shelf: ManagedShelf,
        onClose: @escaping () -> Void,
        onMoveToNewShelf: @escaping ([ShelfItem]) -> Void = { _ in }
    ) {
        self.shelf = shelf
        store = shelf.store
        self.onClose = onClose
        self.onMoveToNewShelf = onMoveToNewShelf
    }

    var items: [ShelfItem] {
        store.items
    }

    // The card deliberately does not scale when a drag comes over it.
    //
    // Lifting it moved the close button and the actions menu with it, and
    // watching the chrome shuffle sideways is more distracting than the
    // feedback is useful. The border and the shadow say "this will land
    // here" without moving anything the user might be aiming at. What gives
    // under a landing item is the item stack inside, not the frame.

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
        "\(shelf.isExpanded)-\(shelf.colour.rawValue)-\(shelf.isDropTargeted)"
    }

    /// Arriving: the card grows the last few percent into place while the
    /// window fades up. Here rather than as a window resize, which laid the
    /// content out again at every size on the way.
    @State private var isArriving = false

    /// The card in its window.
    ///
    /// At rest the card fills the window inside its shadow margin. While it
    /// changes size (`ManagedShelf.animateCard`), three layers each do one
    /// thing and nothing that is an `NSView` changes size:
    ///
    /// - the **backdrop** is laid out once, at the canvas that holds the card
    ///   before and after, and stays still;
    /// - the **contents** are laid out once at their final size and only
    ///   translate with the card's top edge;
    /// - the **card** is a rounded mask whose frame the spring moves — it
    ///   reveals or hides the still backdrop and contents.
    var body: some View {
        GeometryReader { window in
            let pad = ShelfMetrics.shadowPadding
            let rest = CGRect(
                x: pad, y: pad,
                width: max(window.size.width - pad * 2, 0),
                height: max(window.size.height - pad * 2, 0)
            )
            let card = shelf.cardFrameInWindow ?? rest
            let canvas = shelf.cardCanvasInWindow ?? card

            ZStack(alignment: .topLeading) {
                backdrop
                    .frame(width: canvas.width, height: canvas.height)
                    .offset(x: canvas.minX, y: canvas.minY)

                states(card: card)
                    // Centred on the card and hung from its top edge; only
                    // translated as the card moves, never laid out again.
                    .frame(width: window.size.width, height: window.size.height, alignment: .top)
                    .offset(x: card.midX - window.size.width / 2, y: card.minY)
            }
            .frame(width: window.size.width, height: window.size.height, alignment: .topLeading)
            .mask(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .frame(width: card.width, height: card.height)
                    .offset(x: card.minX, y: card.minY)
            }
            .modifier(ShelfGlass(
                cornerRadius: cornerRadius,
                tint: shelf.colour.isTinted ? shelf.colour.tint : nil,
                isTargeted: shelf.isDropTargeted,
                isLiquidGlass: isLiquidGlass,
                card: card
            ))
            .overlay(alignment: .topLeading) {
                toasts
                    .frame(width: card.width, height: card.height, alignment: .bottom)
                    .offset(x: card.minX, y: card.minY)
            }
            // The corners change on the same spring as the card's frame.
            .animation(Motion.shelfResize, value: shelf.isExpanded)
            .animation(Motion.smooth, value: shelf.isReceivingDrop)
            .scaleEffect(
                isArriving ? Motion.appearScale : 1,
                anchor: UnitPoint(
                    x: window.size.width > 0 ? card.midX / window.size.width : 0.5,
                    y: window.size.height > 0 ? card.minY / window.size.height : 0
                )
            )
        }
        .onChange(of: shelf.arrivals) { _ in
            guard !Motion.isReduced else { return }
            isArriving = true
            DispatchQueue.main.async {
                withAnimation(Motion.bouncy) { isArriving = false }
            }
        }
        // The drop itself is handled in AppKit, on the panel's hosting view
        // (see DragReportingHostingView): a drag out of a browser or Photos
        // is a file promise, and the item providers SwiftUI's `.onDrop`
        // hands over cannot claim one.
        // Esc is handled by FloatingPanel.cancelOperation(_:).
    }

    /// Mid-transition, each state is laid out at its own final size and the
    /// card reveals it, rather than reflowing it on every frame of the
    /// resize — the grid's columns used to jump from one to three as the
    /// shelf widened.
    private var isResizing: Bool {
        shelf.cardFrameInWindow != nil
    }

    /// The leaving state goes quickly and the arriving one follows a beat
    /// later, so the two are never both half-there over the middle of the
    /// resize — which read as a double exposure rather than as one shelf
    /// opening.
    ///
    /// And each state moves the way the card does. Opening, the small card's
    /// contents grow on past their size as they go, and the detail view
    /// grows into place; closing, the detail view shrinks away and the pile
    /// settles down from slightly large. Both anchored at the top centre,
    /// where the card grows from — so it reads as one shelf getting bigger
    /// or smaller, not as one view being swapped for another.
    private static func stateTransition(scale: CGFloat, arrivingAfter delay: Double) -> AnyTransition {
        guard !Motion.isReduced else { return .identity }
        let movement = AnyTransition.scale(scale: scale, anchor: .top).combined(with: .opacity)
        return .asymmetric(
            insertion: movement.animation(.spring(response: 0.34, dampingFraction: 0.86).delay(delay)),
            removal: movement.animation(.easeOut(duration: 0.14))
        )
    }

    /// The glass, laid out at the canvas — which at rest is the card.
    private var backdrop: some View {
        ZStack {
            VisualEffectBackground(
                cornerRadius: cornerRadius,
                tint: shelf.colour.isTinted ? NSColor(shelf.colour.tint) : nil,
                prefersLiquidGlass: isLiquidGlass
            )
            // Rebuilt, not updated, when the setting flips: the two
            // looks are different kinds of view.
            .id(isLiquidGlass)

            // Liquid Glass is far clearer than the HUD material, and the
            // shelf's text and controls are light — over a white window they
            // would wash out. A faint scrim keeps them legible without
            // hiding the glass.
            if isLiquidGlass {
                ShelfInk.recessed(0.22)
                    .allowsHitTesting(false)
            }
        }
    }

    /// The collapsed card or the detail view — at the card's size when at
    /// rest, at their own final size mid-transition.
    private func states(card: CGRect) -> some View {
        ZStack(alignment: .top) {
            if shelf.isExpanded {
                let size = isResizing ? ShelfMetrics.size(expanded: true, itemCount: items.count) : card.size
                ShelfDetailView(
                    shelf: shelf,
                    items: items,
                    isDropTargeted: shelf.isDropTargeted,
                    actions: actions,
                    target: actionTarget,
                    isEditingName: $isEditingName,
                    callbacks: callbacks(for:)
                )
                .frame(width: size.width, height: size.height)
                .transition(Self.stateTransition(scale: 0.9, arrivingAfter: 0.06))
            } else {
                let size = isResizing ? ShelfMetrics.collapsedSize : card.size
                ShelfCollapsedView(
                    shelf: shelf,
                    items: items,
                    isDropTargeted: shelf.isDropTargeted,
                    actions: actions,
                    target: actionTarget,
                    onCloseOrClear: closeOrClear,
                    // Dragging the whole shelf exports a zip of its contents,
                    // so it always copies — "move" there would mean emptying
                    // the shelf, which isn't what that gesture means.
                    onDragStarted: noteDragStarted
                )
                .frame(width: size.width, height: size.height)
                // Later than the detail view arrives: collapsing, the card
                // is still shrinking, and the pile should land into a card
                // that has nearly reached its size.
                .transition(Self.stateTransition(scale: 1.12, arrivingAfter: 0.1))
            }
        }
    }

    @ViewBuilder
    private var toasts: some View {
        if let status = shelf.status {
            statusToast(status)
                // A new message replaces the old one rather than
                // rewriting it in place.
                .id(status.id)
        } else if shelf.isReceivingDrop {
            receivingIndicator
        }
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
        .modifier(ToastChrome(isCollapsed: !shelf.isExpanded))
    }

    private func statusToast(_ status: ShelfStatus) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: status.systemImage)
                .foregroundColor(status.tint)
            Text(status.message)
                .font(.system(size: 11))
                // Two lines rather than an ellipsis: the collapsed card is
                // narrow, and "Nothing on the clipboard to add" is the kind
                // of message that matters in full.
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .modifier(ToastChrome(isCollapsed: !shelf.isExpanded))
    }

    // MARK: - Wiring

    /// What the shelf-wide actions act on: the selection when there is one,
    /// everything otherwise — which is what the menu says on its own labels.
    var targetItems: [ShelfItem] {
        let selected = items.filter { shelf.selectedItemIDs.contains($0.id) }
        return selected.isEmpty ? items : selected
    }

    var targetURLs: [URL] {
        targetItems.compactMap(\.resolvedURL)
    }

    var actionTarget: ShelfActionTarget {
        let target = targetItems
        return ShelfActionTarget(
            count: target.count,
            areAllFiles: !target.isEmpty && target.allSatisfy { $0.type == .file || $0.type == .image }
        )
    }

    var actions: ShelfActions {
        ShelfActions(
            applicationsThatOpenItems: { ShelfActionsService.applications(opening: targetURLs) },
            onOpenWith: { application in ShelfActionsService.open(targetURLs, withApplicationAt: application) },
            onOpen: { ShelfActionsService.open(targetURLs) },
            onReveal: { ShelfActionsService.reveal(targetURLs) },
            onQuickLook: { shelf.panel?.showQuickLook() },
            onAirDrop: { send(via: .sendViaAirDrop, called: "AirDrop") },
            onMessages: { send(via: .composeMessage, called: "Messages") },
            onShare: shareTargetItems,
            onAddFromClipboard: { shelf.pasteIntoShelf() },
            onCopyAll: copyTargetItems,
            onCopyTo: copyToFolder,
            onMoveTo: moveTargetsToFolder,
            onCompress: compressToZip,
            onBatchRename: batchRename,
            onCopyPath: copyPaths,
            onGetInfo: getInfo,
            onMoveToTrash: moveToTrash,
            onRunCustomAction: runCustomAction,
            onRenameShelf: {
                shelf.isExpanded = true // the name is only shown (and editable) in the detail header
                isEditingName = true
                shelf.hasCustomName = true
            },
            onSetColour: { shelf.colour = $0 },
            onClear: { shelf.clearContents() },
            onSettings: { AppDelegate.shared?.openSettings() },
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
            onDragStarted: { noteDragStarted(of: item) },
            onResizeImage: { preset in resizeImage(item, to: preset) },
            onMarkup: { markup(item) }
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
        // Dragging one of a selection carries the selection, as in Finder.
        let carried = shelf.selectedItemIDs.contains(item.id)
            ? items.filter { shelf.selectedItemIDs.contains($0.id) }.map(\.id)
            : [item.id]
        ShelfItemDrag.origin = (shelf.id, carried)
        guard DragOutOperation.current() == .move else { return }
        shelf.itemsToRemoveAfterDragOut.insert(item.id)
    }

    private func noteDragStarted() {
        shelf.hidesAfterDragOut = !NSEvent.modifierFlags.contains(.shift)
        ShelfItemDrag.origin = nil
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
        shelf.clearContents()
        showStatus("Shelf emptied")
    }

    // Nothing to do here any more: the give now belongs to whatever is
    // holding the items, so the shelf's frame — and the buttons in its
    // corners — stay exactly where they are.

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

    func compressToZip() {
        // InstantActionsService guarantees this callback lands on the main
        // thread, so no extra DispatchQueue.main.async wrapping is needed.
        InstantActionsService.shared.compressToZip(items: targetItems) { result in
            switch result {
            case let .success(zipURL):
                store.add(ShelfItem(url: zipURL))
                showStatus("Created \(zipURL.lastPathComponent)")
            case let .failure(error):
                showStatus("Compression error: \(error.localizedDescription)", kind: .failure)
            }
        }
    }

    func showStatus(_ message: LocalizedStringResource, kind: ShelfStatus.Kind = .success) {
        shelf.showStatus(message, kind: kind)
    }
}

/// Where a toast sits and how it looks.
///
/// On the collapsed card it floats **above** the summary pill, not over it:
/// sat at the bottom edge, a toast covered the very button that opens the
/// shelf for three seconds after every paste — the moment you'd want to
/// open it and see what arrived. On the open shelf there is no pill, and it
/// keeps to the bottom edge.
///
/// It never takes a click: whatever is under it stays usable.
private struct ToastChrome: ViewModifier {
    let isCollapsed: Bool

    /// Clears the collapsed card's pill: its 11pt bottom margin, its own
    /// height, and a little air.
    private static let aboveCollapsedPill: CGFloat = 48

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.thickMaterial))
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            .padding(.horizontal, 10)
            .padding(.bottom, isCollapsed ? Self.aboveCollapsedPill : 10)
            .allowsHitTesting(false)
            .transition(
                .asymmetric(
                    insertion: .offset(y: 6).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .bottom)),
                    removal: .opacity
                )
            )
    }
}
