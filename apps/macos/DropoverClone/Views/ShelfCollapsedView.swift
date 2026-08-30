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

    /// Set for a moment as an item lands, so the pile compresses under it.
    @State private var landing = false

    /// How an item joins the pile.
    ///
    /// Restrained on purpose. The first version came in from 46pt away,
    /// turned 14° and scaled from 0.55 — which is a web animation: it draws
    /// attention to the transition rather than to the thing that arrived.
    /// AppKit's own insertions are quick, small, and mostly a fade with a
    /// little scale; the movement exists to say *where the thing came from*,
    /// not to perform.
    ///
    /// So: a short fall from just above its resting place, and a scale close
    /// enough to 1 that it reads as settling rather than growing. No
    /// rotation — the pile's fan is a layout, and an item spinning into it
    /// fights that.
    private static var insertion: AnyTransition {
        .asymmetric(
            insertion: .scale(scale: 0.88)
                .combined(with: .opacity)
                .combined(with: .offset(y: -16)),
            removal: .scale(scale: 0.92).combined(with: .opacity)
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                // First in the stack, so it is drawn *behind* the corner
                // buttons rather than over them.
                ShelfGrabHandle()

                HStack(alignment: .top) {
                    CircleGhostButton(systemName: "xmark", help: "Close shelf (hold ⌥ to empty it instead)", action: onCloseOrClear)
                    Spacer()
                    ShelfActionsMenu(shelf: shelf, hasItems: !items.isEmpty, actions: actions)
                }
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
                ShelfItemThumbnail(item: item, size: 50)
                    // Lighter and wider than before: a heavy shadow on a
                    // tight fan turned three documents into one dark blob.
                    .shadow(color: .black.opacity(0.10), radius: 2.5, y: 1)
                    .rotationEffect(.degrees(Double(index - 1) * 8))
                    .offset(x: CGFloat(index - 1) * 18, y: CGFloat(1 - index) * 3)
                    .zIndex(Double(index))
                    .transition(Self.insertion)
            }
        }
        .frame(height: 62)
        // The stack gives under what lands on it. The card can't — moving it
        // would shuffle the buttons in its corners — but the pile itself is
        // exactly the thing that should take the weight.
        .scaleEffect(landing ? 0.965 : 1)
        .animation(Motion.items, value: items.map(\.id))
        .animation(Motion.settle, value: landing)
        .onChange(of: items.count) { _ in
            guard !Motion.isReduced else { return }
            landing = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                landing = false
            }
        }
        .onDrag {
            onDragStarted()
            return ShelfItemDrag.zipProvider(for: items, shelfName: shelf.name)
        }
        .help("Drag to take the whole shelf as one zip")
    }
}
