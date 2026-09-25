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
    let target: ShelfActionTarget
    /// Close, unless ⌥ is held — then empty the shelf and keep it open
    /// (Dropover's Tip #13).
    let onCloseOrClear: () -> Void
    let onDragStarted: () -> Void

    /// Set for a moment as an item lands, so the pile compresses under it.
    @State private var landing = false

    /// How an item joins the pile.
    ///
    /// **Upward, from below the pile.** It used to come down from above,
    /// which is backwards: you are putting something *onto* a shelf, and
    /// things that land on a surface arrive at it, they don't descend onto
    /// it from off-screen. Rising into place is also what the real Dropover
    /// does, and side by side it is the difference between an item appearing
    /// and an item being *put there*.
    ///
    /// Restrained otherwise. An earlier version came in from 46pt away,
    /// turned 14° and scaled from 0.55, which draws attention to the
    /// transition rather than to what arrived. AppKit's own insertions are
    /// quick and small: the movement says where a thing came from, it
    /// doesn't perform.
    private static var insertion: AnyTransition {
        .asymmetric(
            insertion: .offset(y: 22)
                .combined(with: .opacity)
                .combined(with: .scale(scale: 0.9)),
            // Leaving is quieter than arriving, and goes back the way it
            // came rather than inventing a second direction.
            removal: .offset(y: 10).combined(with: .opacity)
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                // First in the stack, so it is drawn *behind* the corner
                // buttons rather than over them.
                ShelfGrabHandle(indicator: shelf.indicatorColour)

                HStack(alignment: .top) {
                    CircleGhostButton(systemName: "xmark", help: "Close shelf (hold ⌥ to empty it instead)", action: onCloseOrClear)
                    Spacer()
                    ShelfActionsMenu(shelf: shelf, target: target, actions: actions)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)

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
                // In the summary pill's place, so the card's vertical rhythm
                // is identical in both states and nothing shifts the moment
                // the first item lands.
                ShelfActionPill(action: .paste(actions.onAddFromClipboard))
                    .padding(.bottom, 11)
            } else {
                ShelfSummaryPill(title: shelf.hasCustomName ? shelf.name : ShelfItemSummary.title(for: items)) {
                    shelf.isExpanded = true
                }
                .padding(.bottom, 11)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            // Nothing here moves or grows.
            //
            // It used to scale 16% and shift 3pt down to "lean toward" the
            // incoming file. Both are transforms — they change nothing about
            // layout — so what they produced was an icon visibly sliding and
            // growing while everything around it stayed put, which reads as
            // a glitch rather than as a response. Same rule as the corner
            // controls: the geometry holds still and the colour answers.
            Image(systemName: "arrow.down.doc.fill")
                .font(.system(size: 26))
                .foregroundColor(isDropTargeted ? .accentColor : .secondary.opacity(0.45))
                .accessibilityHidden(true)
            // Given the full width rather than sized to its own glyphs.
            //
            // "Drag & Drop" and "Drop it here" are not the same width, so a
            // box that hugged its text changed size when the label changed —
            // and since the stack centres its children on the *widest* one,
            // that shifted the icon sideways every time a drag arrived. The
            // box is constant now; only the letters inside it change.
            Text(isDropTargeted ? LocalizedStringKey("Drop it here") : LocalizedStringKey("Drag & Drop"))
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(isDropTargeted ? .accentColor : .secondary.opacity(0.8))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 6)
        .animation(Motion.snappy, value: isDropTargeted)
    }

    /// The newest items fanned out, newest on top — and draggable as the
    /// files themselves, which is how the whole shelf leaves in a single
    /// gesture.
    private var itemStack: some View {
        ZStack {
            ForEach(Array(items.suffix(3).enumerated()), id: \.element.id) { index, item in
                ShelfItemThumbnail(item: item, width: 50, height: 62, cornerRadius: 5, fills: true)
                    // Lighter and wider than before: a heavy shadow on a
                    // tight fan turned three documents into one dark blob.
                    .shadow(color: .black.opacity(0.10), radius: 2.5, y: 1)
                    .rotationEffect(.degrees(Double(index - 1) * 7))
                    .offset(x: CGFloat(index - 1) * 16, y: CGFloat(1 - index) * 3)
                    .zIndex(Double(index))
                    .transition(Self.insertion)
            }
        }
        .frame(height: 72)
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
        // An AppKit drag source rather than `.onDrag`, which can only ever
        // hand over one item — which is why this used to bundle the shelf
        // into a zip and rename everything inside it.
        .overlay(
            ShelfStackDrag(
                items: { items },
                shelfName: { shelf.name },
                onDragStarted: onDragStarted
            )
        )
        .help("Drag to take everything out — hold ⌥ for a zip instead")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ShelfItemSummary.title(for: items))
        .accessibilityHint("Drag to take everything out")
    }
}
