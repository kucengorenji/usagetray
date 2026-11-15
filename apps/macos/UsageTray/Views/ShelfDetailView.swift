import SwiftUI

/// The shelf expanded: every item, with what's selected called out in the
/// header, and a grid/list switch.
struct ShelfDetailView: View {
    @ObservedObject var shelf: ManagedShelf
    let items: [ShelfItem]
    let isDropTargeted: Bool
    let actions: ShelfActions
    let target: ShelfActionTarget
    @Binding var isEditingName: Bool
    @State private var hoveredMode: ShelfViewMode?
    /// The items' own height, measured — so a scroller appears only when
    /// they don't fit.
    @State private var contentHeight: CGFloat = 0
    /// Room kept for a scroller that takes up space, whether it is showing
    /// or not — `scrollbar-gutter: stable`, in CSS terms.
    @State private var scrollerGutter = Self.gutterForCurrentScrollerStyle()
    @FocusState private var nameFieldFocused: Bool
    /// The rubber band being drawn, in global coordinates.
    @State private var band: CGRect?
    /// What was selected when the band started, when ⌘ or ⇧ keeps it.
    @State private var bandBase: Set<ShelfItem.ID>?
    /// Built per item by `ShelfView`, which owns the selection and the
    /// actions that touch the store.
    let callbacks: (ShelfItem) -> ShelfItemCallbacks

    private static let gridColumns = [GridItem(.adaptive(minimum: 112), spacing: 6)]

    /// Arriving items rise into place from below, the same gesture the
    /// collapsed pile uses — a shelf that catches things one way when it is
    /// small and another way when it is open reads as two different shelves.
    ///
    /// Leaving is quieter than arriving: taking something away shouldn't be
    /// as loud as adding it.
    private static var itemArrival: AnyTransition {
        .asymmetric(
            insertion: .offset(y: 16)
                .combined(with: .opacity)
                .combined(with: .scale(scale: 0.94)),
            // Shrinking away rather than dropping: it reads as the item
            // going, where a slide down read as it falling off.
            removal: .scale(scale: 0.8).combined(with: .opacity)
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.25)

            if items.isEmpty {
                emptyState
            } else {
                content
            }
        }
    }

    private var header: some View {
        ZStack(alignment: .top) {
            // Behind the header controls, never over them.
            ShelfGrabHandle(indicator: shelf.indicatorColour)

            HStack(spacing: 10) {
                CircleGhostButton(systemName: "chevron.left", help: "Collapse the shelf") {
                    shelf.isExpanded = false
                }

                VStack(alignment: .leading, spacing: 1) {
                    title
                    Text(ShelfItemSummary.subtitle(for: items, selectedIDs: shelf.selectedItemIDs))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                airDropButton
                viewModeButton(.grid, systemName: "square.grid.2x2", help: "Grid view")
                viewModeButton(.list, systemName: "list.bullet", help: "List view")
                ShelfActionsMenu(shelf: shelf, target: target, actions: actions)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 10)
    }

    /// The shelf's own name once it's been renamed, otherwise a description
    /// of what's on it ("11 Images") — the same thing Dropover shows.
    @ViewBuilder
    private var title: some View {
        if isEditingName {
            TextField("Shelf name", text: $shelf.name, onCommit: { isEditingName = false })
                .textFieldStyle(.plain)
                .font(.system(size: 14, weight: .semibold))
                // Ready to type into: Rename Shelf… used to show the field
                // and then need a second click before it took any keys.
                .focused($nameFieldFocused)
                .onAppear { nameFieldFocused = true }
        } else {
            Text(shelf.hasCustomName ? shelf.name : ShelfItemSummary.title(for: items))
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
                .help("Double-click to rename")
                .onTapGesture(count: 2) { isEditingName = true }
        }
    }

    /// One click from a selection to the AirDrop window — drop a pile of
    /// photos, pick the ones you want, send them to a phone. Acts on the
    /// selection when there is one and on everything otherwise, like the
    /// actions menu, and says which in its tooltip.
    ///
    /// macOS doesn't let an app choose the receiving device, so the last
    /// step — picking the phone — is always the system's AirDrop window.
    private var airDropButton: some View {
        let help: LocalizedStringKey = target.isEmpty ? "AirDrop" : "AirDrop \(target.count) \(target.noun.lowercased())"
        return CircleGhostButton(systemName: "dot.radiowaves.up.forward", help: help, action: actions.onAirDrop)
            .disabled(target.isEmpty)
            .opacity(target.isEmpty ? 0.4 : 1)
    }

    private func viewModeButton(_ mode: ShelfViewMode, systemName: String, help: LocalizedStringKey) -> some View {
        Button { shelf.viewMode = mode } label: {
            // Same chrome as every other corner control, plus a lit ring
            // when it is the mode in use. Selected reads as *lit*, not as
            // filled with accent colour — a bold blue disc in the header
            // pulled the eye away from the items, which are the point.
            Image(systemName: systemName)
                .shelfCircleChrome(isHovered: hoveredMode == mode)
                .overlay(
                    Circle()
                        .strokeBorder(ShelfInk.raised(shelf.viewMode == mode ? 0.32 : 0), lineWidth: 1)
                        .animation(Motion.snappy, value: shelf.viewMode)
                )
        }
        .buttonStyle(ShelfControlStyle())
        .shelfPointer(Binding(
            get: { hoveredMode == mode },
            set: { hoveredMode = $0 ? mode : nil }
        ))
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(shelf.viewMode == mode ? .isSelected : [])
    }

    /// The action tiles after the last item. A lone file gets Reveal in
    /// Finder beside it, as in Dropover; there is always a way to paste.
    ///
    /// With one item that is three cells — still one row, which is what
    /// `ShelfMetrics.expandedSize` assumes.
    private var trailingActions: [ShelfTileAction] {
        var tiles: [ShelfTileAction] = []
        if items.count == 1, items[0].resolvedURL?.isFileURL == true {
            tiles.append(.reveal(actions.onReveal))
        }
        tiles.append(.paste(actions.onAddFromClipboard))
        return tiles
    }

    private var content: some View {
        GeometryReader { viewport in
            ScrollView {
                Group {
                    if shelf.viewMode == .grid {
                        LazyVGrid(columns: Self.gridColumns, spacing: 8) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                ShelfItemTile(item: item, isSelected: shelf.selectedItemIDs.contains(item.id), callbacks: callbacks(item))
                                    .reportsShelfItemFrame(item.id)
                                    .overlay(alignment: .leading) { insertionMarker(before: index) }
                                    .overlay(alignment: .trailing) { insertionMarker(after: index) }
                                    .transition(Self.itemArrival)
                            }
                            ForEach(Array(trailingActions.enumerated()), id: \.offset) { _, action in
                                ShelfActionTile(action: action)
                            }
                        }
                    } else {
                        LazyVStack(spacing: 6) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                ShelfItemRow(item: item, isSelected: shelf.selectedItemIDs.contains(item.id), callbacks: callbacks(item))
                                    .reportsShelfItemFrame(item.id)
                                    .overlay(alignment: .top) { insertionMarker(before: index) }
                                    .overlay(alignment: .bottom) { insertionMarker(after: index) }
                                    .transition(Self.itemArrival)
                            }
                            ForEach(Array(trailingActions.enumerated()), id: \.offset) { _, action in
                                ShelfActionRow(action: action)
                            }
                        }
                    }
                }
                .padding(10)
                // How tall the items actually are, before the minimum height
                // below stretches them to fill the view.
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: ContentHeightKey.self, value: proxy.size.height)
                    }
                )
                // Things dropped somewhere should look like they landed, and
                // things removed shouldn't leave a hole that snaps shut.
                .animation(Motion.items, value: items.map(\.id))
                .animation(Motion.smooth, value: shelf.viewMode)
                // At least the height of the view, so the empty space under
                // a short shelf still takes a rubber band or a click.
                .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .top)
                .background(selectionSurface)
                // With legacy scrollers — "Show scroll bars: Always", or
                // Automatic with a mouse attached — the scroller takes its
                // width out of the content. It comes and goes (only while
                // the items overflow, never mid-resize), so the grid was
                // narrowed and widened by 17pt as it did, and the tiles
                // jumped sideways. The space is kept for it throughout, so
                // the content is always the same width.
                .padding(.trailing, showsScroller(in: viewport.size.height) ? 0 : scrollerGutter)
            }
            // A scroller only where there is something to scroll to, and
            // never mid-resize. macOS flashes an overlay scroller whenever a
            // scroll view's content or size changes, so every open, close,
            // arrival and zip showed one for a moment over a shelf that
            // didn't scroll at all. Nothing to scroll also means no elastic
            // bounce under a trackpad swipe.
            .scrollIndicators(showsScroller(in: viewport.size.height) ? .automatic : .never)
            .scrollDisabled(contentHeight <= viewport.size.height + 0.5)
        }
        .onPreferenceChange(ContentHeightKey.self) { contentHeight = $0 }
        // Plugging in a mouse or changing the setting switches styles live.
        .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
            scrollerGutter = Self.gutterForCurrentScrollerStyle()
        }
        .onPreferenceChange(ShelfItemFramesKey.self) { shelf.itemFrames = $0 }
        .overlay(rubberBand)
        .animation(Motion.snappy, value: shelf.reorderInsertionIndex)
    }

    /// The width a scroller takes from the content: none for overlay
    /// scrollers, which float over it; the legacy scroller's width otherwise.
    static func gutterForCurrentScrollerStyle() -> CGFloat {
        guard NSScroller.preferredScrollerStyle == .legacy else { return 0 }
        return NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
    }

    private func showsScroller(in viewportHeight: CGFloat) -> Bool {
        shelf.cardFrameInWindow == nil && contentHeight > viewportHeight + 0.5
    }

    // MARK: - Rubber-band selection

    /// The space between items: a click there clears the selection, and a
    /// drag draws a rubber band, as on the Finder desktop. The items sit on
    /// top of it, so a press on one still selects or drags that item.
    private var selectionSurface: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture {
                shelf.selectedItemIDs.removeAll()
            }
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .onChanged { value in
                        // ⌘ or ⇧ adds to what was already selected.
                        let base = bandBase ?? (NSEvent.modifierFlags.isDisjoint(with: [.command, .shift]) ? [] : shelf.selectedItemIDs)
                        bandBase = base
                        let rect = CGRect(
                            x: min(value.startLocation.x, value.location.x),
                            y: min(value.startLocation.y, value.location.y),
                            width: abs(value.location.x - value.startLocation.x),
                            height: abs(value.location.y - value.startLocation.y)
                        )
                        band = rect
                        shelf.selectedItemIDs = base.union(ShelfGridGeometry.items(in: rect, frames: shelf.itemFrames))
                    }
                    .onEnded { _ in
                        band = nil
                        bandBase = nil
                        shelf.lastSelectedItemID = items.last { shelf.selectedItemIDs.contains($0.id) }?.id
                    }
            )
    }

    private var rubberBand: some View {
        GeometryReader { proxy in
            if let band {
                let origin = proxy.frame(in: .global).origin
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
                    .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1))
                    .frame(width: band.width, height: band.height)
                    .position(x: band.midX - origin.x, y: band.midY - origin.y)
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - Reorder marker

    /// A bar in the gap where a dragged item would land — before the item
    /// at `index`, or after it when it is the last one.
    @ViewBuilder
    private func insertionMarker(before index: Int) -> some View {
        if shelf.reorderInsertionIndex == index {
            marker
        }
    }

    @ViewBuilder
    private func insertionMarker(after index: Int) -> some View {
        if index == items.count - 1, shelf.reorderInsertionIndex == items.count {
            marker
        }
    }

    /// Vertical between tiles, horizontal between rows; centred in the gap.
    private var marker: some View {
        let isList = shelf.viewMode == .list
        return Capsule()
            .fill(Color.accentColor)
            .frame(width: isList ? nil : 3, height: isList ? 3 : nil)
            .padding(isList ? .horizontal : .vertical, 8)
            .offset(
                x: isList ? 0 : (shelf.reorderInsertionIndex == items.count ? 4.5 : -4.5),
                y: isList ? (shelf.reorderInsertionIndex == items.count ? 4.5 : -4.5) : 0
            )
            .transition(.opacity)
            .allowsHitTesting(false)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "arrow.down.doc.fill")
                .font(.system(size: 34))
                .foregroundColor(isDropTargeted ? .accentColor : .secondary.opacity(0.45))
                .accessibilityHidden(true)
            Text("Drop files, links, or text to stage them")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
            ShelfActionPill(action: .paste(actions.onAddFromClipboard))
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The height of the detail view's items, before they are stretched to fill.
private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
