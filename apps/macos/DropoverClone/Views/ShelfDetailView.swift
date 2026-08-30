import SwiftUI

/// The shelf expanded: every item, with what's selected called out in the
/// header, and a grid/list switch.
struct ShelfDetailView: View {
    @ObservedObject var shelf: ManagedShelf
    let items: [ShelfItem]
    let isDropTargeted: Bool
    let actions: ShelfActions
    @Binding var isEditingName: Bool
    /// Built per item by `ShelfView`, which owns the selection and the
    /// actions that touch the store.
    let callbacks: (ShelfItem) -> ShelfItemCallbacks

    private static let gridColumns = [GridItem(.adaptive(minimum: 104), spacing: 8)]

    /// Arriving items drop in from just above their place in the list, the
    /// same gesture the collapsed pile uses — a shelf that catches things
    /// one way when it is small and another way when it is open reads as two
    /// different shelves.
    ///
    /// Leaving is quieter: removing something shouldn't be as loud as adding
    /// it.
    private static var itemArrival: AnyTransition {
        .asymmetric(
            insertion: .scale(scale: 0.82)
                .combined(with: .opacity)
                .combined(with: .offset(y: -18)),
            removal: .scale(scale: 0.9).combined(with: .opacity)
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
            ShelfGrabHandle()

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

                viewModeButton(.grid, systemName: "square.grid.2x2", help: "Grid view")
                viewModeButton(.list, systemName: "list.bullet", help: "List view")
                ShelfActionsMenu(shelf: shelf, hasItems: !items.isEmpty, actions: actions)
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

    private func viewModeButton(_ mode: ShelfViewMode, systemName: String, help: String) -> some View {
        Button { shelf.viewMode = mode } label: {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(shelf.viewMode == mode ? .accentColor : .secondary)
                .frame(width: ShelfMetrics.circleButtonDiameter, height: ShelfMetrics.circleButtonDiameter)
                .background(Circle().fill(Color.primary.opacity(shelf.viewMode == mode ? 0.12 : 0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(ShelfControlStyle())
        .help(help)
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
                    }
                } else {
                    LazyVStack(spacing: 6) {
                        ForEach(items) { item in
                            ShelfItemRow(item: item, isSelected: shelf.selectedItemIDs.contains(item.id), callbacks: callbacks(item))
                                .transition(Self.itemArrival)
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
            Text("Drop files, links, or text to stage them")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
