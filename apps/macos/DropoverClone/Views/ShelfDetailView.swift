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
            removal: .offset(y: 8).combined(with: .opacity)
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
        let help = target.isEmpty ? "AirDrop" : "AirDrop \(target.count) \(target.noun.lowercased())"
        return CircleGhostButton(systemName: "dot.radiowaves.up.forward", help: help, action: actions.onAirDrop)
            .disabled(target.isEmpty)
            .opacity(target.isEmpty ? 0.4 : 1)
    }

    private func viewModeButton(_ mode: ShelfViewMode, systemName: String, help: String) -> some View {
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
        ScrollView {
            Group {
                if shelf.viewMode == .grid {
                    LazyVGrid(columns: Self.gridColumns, spacing: 8) {
                        ForEach(items) { item in
                            ShelfItemTile(item: item, isSelected: shelf.selectedItemIDs.contains(item.id), callbacks: callbacks(item))
                                .transition(Self.itemArrival)
                        }
                        ForEach(Array(trailingActions.enumerated()), id: \.offset) { _, action in
                            ShelfActionTile(action: action)
                        }
                    }
                } else {
                    LazyVStack(spacing: 6) {
                        ForEach(items) { item in
                            ShelfItemRow(item: item, isSelected: shelf.selectedItemIDs.contains(item.id), callbacks: callbacks(item))
                                .transition(Self.itemArrival)
                        }
                        ForEach(Array(trailingActions.enumerated()), id: \.offset) { _, action in
                            ShelfActionRow(action: action)
                        }
                    }
                }
            }
            .padding(10)
            // Things dropped somewhere should look like they landed, and
            // things removed shouldn't leave a hole that snaps shut.
            .animation(Motion.items, value: items.map(\.id))
            .animation(Motion.smooth, value: shelf.viewMode)
        }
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
