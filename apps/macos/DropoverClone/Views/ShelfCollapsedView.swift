import SwiftUI

/// The shelf's default state: a small square card with its controls tucked
/// into the corners, the items fanned in the middle, and a pill along the
/// bottom that expands it.
///
/// This is what Dropover shows while you're still collecting things — the
/// full list is a deliberate second step, not the default view.
struct ShelfCollapsedView: View {
    @ObservedObject var shelf: ManagedShelf
    let items: [ShelfItem]
    let isDropTargeted: Bool
    let actions: ShelfActions
    /// Close, unless ⌥ is held — then empty the shelf and keep it open
    /// (Dropover's Tip #13).
    let onCloseOrClear: () -> Void
    let onDragStarted: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                HStack(alignment: .top) {
                    CircleGhostButton(systemName: "xmark", help: "Close shelf (hold ⌥ to empty it instead)", action: onCloseOrClear)
                    Spacer()
                    ShelfActionsMenu(shelf: shelf, hasItems: !items.isEmpty, actions: actions)
                }
                ShelfGrabHandle()
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)

            Spacer(minLength: 0)

            Group {
                if items.isEmpty {
                    emptyState
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                } else {
                    itemStack
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                }
            }
            .animation(Motion.items, value: items.isEmpty)

            Spacer(minLength: 0)

            if items.isEmpty {
                // Keeps the card's vertical rhythm identical in both states,
                // so nothing shifts the moment the first item lands.
                Color.clear.frame(height: 30)
            } else {
                ShelfSummaryPill(title: ShelfItemSummary.title(for: items)) {
                    shelf.isExpanded = true
                }
                .padding(.bottom, 14)
                // The label changes as items land ("2 Images" → "3 Images");
                // crossfading it keeps that from reading as a flicker.
                .id(ShelfItemSummary.title(for: items))
                .transition(.opacity)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "arrow.down.doc.fill")
                .font(.system(size: 30))
                .foregroundColor(isDropTargeted ? .accentColor : .secondary.opacity(0.45))
                // Leans toward the incoming file rather than only lighting
                // up, so an empty shelf reads as reaching for the drop.
                .scaleEffect(isDropTargeted ? 1.16 : 1)
                .offset(y: isDropTargeted ? 3 : 0)
            Text(isDropTargeted ? "Drop it here" : "Drag & Drop")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(isDropTargeted ? .accentColor : .secondary)
        }
        .padding(.bottom, 6)
        .animation(Motion.items, value: isDropTargeted)
    }

    /// The newest items fanned out, newest on top — and draggable as one
    /// zip, which is how the whole shelf leaves in a single gesture.
    private var itemStack: some View {
        ZStack {
            ForEach(Array(items.suffix(3).enumerated()), id: \.element.id) { index, item in
                Image(nsImage: item.icon)
                    .resizable().scaledToFit()
                    .frame(width: 50, height: 50)
                    .cornerRadius(6)
                    .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
                    .rotationEffect(.degrees(Double(index - 1) * 6))
                    .offset(x: CGFloat(index - 1) * 15, y: CGFloat(1 - index) * 2)
                    .zIndex(Double(index))
                    // Dropped onto the pile from above, slightly turned —
                    // the icons are already a fanned stack, so arriving
                    // straight and square looks like they were always there.
                    .transition(
                        .asymmetric(
                            insertion: .scale(scale: 0.6)
                                .combined(with: .opacity)
                                .combined(with: .offset(y: -14)),
                            removal: .scale(scale: 0.8).combined(with: .opacity)
                        )
                    )
            }
        }
        .frame(height: 62)
        .animation(Motion.items, value: items.map(\.id))
        .onDrag {
            onDragStarted()
            return ShelfItemDrag.zipProvider(for: items, shelfName: shelf.name)
        }
        .help("Drag to take the whole shelf as one zip")
    }
}
