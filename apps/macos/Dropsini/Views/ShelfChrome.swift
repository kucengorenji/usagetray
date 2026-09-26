import AppKit
import SwiftUI

/// The shelf's fixed dimensions and shared visual language.
///
/// Both states are explicitly sized rather than sized to fit their content.
/// The panel animates between the two (see `FloatingPanel.animateResize`),
/// and an earlier lesson still applies here: SwiftUI content whose fitting
/// size the panel has to chase is exactly what produced the oversized-header
/// bug documented on `WindowDragHandle`. Fixed sizes make the animation
/// target unambiguous.
enum ShelfMetrics {
    /// Measured against the real Dropover in the same screenshot: ours was
    /// 1.3x wider collapsed and 1.4x wider expanded. The content was never
    /// too small — the card was too big for it, which is what left the icons
    /// stranded in the middle of a large empty pane.
    /// A little taller than wide, as Dropover's is: the pile in the middle
    /// needs room to be seen at the size of a real thumbnail, not a token.
    ///
    /// These are the sizes of the *card*, which is what's seen. From v3.9
    /// until 5.0 the card accidentally filled its whole window, margin and
    /// all, so it was drawn 44pt larger than these numbers said — and those
    /// larger sizes are the ones that were tuned by eye, so they are what
    /// these are now. The window adds `shadowPadding` all round.
    static let collapsedSize = CGSize(width: 208, height: 220)

    static let expandedWidth: CGFloat = 444
    /// The header, and the padding under the last row.
    private static let expandedChrome: CGFloat = 112
    /// One row of the grid, including its label and the gap below it.
    /// Follows the tile: a 74pt thumbnail, two lines of label, and padding.
    private static let gridRowHeight: CGFloat = 128
    /// Three across, which is what 400 points fits. Not private: the tests
    /// need to know where a row wraps without hardcoding the number, which
    /// is what made them break every time the card was resized.
    static let gridColumns = 3
    /// Cells after the items that aren't items: the Paste Clipboard tile.
    /// (Reveal in Finder joins it only beside a single item, which still
    /// fits on the first row.)
    static let trailingTiles = 1
    private static let minimumExpandedHeight: CGFloat = 224
    private static let maximumExpandedHeight: CGFloat = 524

    /// The expanded shelf is as tall as what it holds.
    ///
    /// It used to be a flat 520x420 whatever was on it, so four items left
    /// most of the card empty — a large pane of dark glass with a strip of
    /// content at the top, which is nothing like the real thing and reads as
    /// a window that failed to lay out. Dropover sizes to its contents, and
    /// a shelf holding two things should look like it holds two things.
    ///
    /// The Paste Clipboard tile after the last item takes a cell of its own,
    /// so it is counted — otherwise a full row pushed it onto a row the
    /// window hadn't made room for, out of sight below the fold.
    static func expandedSize(itemCount: Int) -> CGSize {
        let cells = itemCount > 0 ? itemCount + trailingTiles : 0
        let rows = max(1, Int(ceil(Double(cells) / Double(gridColumns))))
        let wanted = expandedChrome + CGFloat(rows) * gridRowHeight
        return CGSize(
            width: expandedWidth,
            height: min(max(wanted, minimumExpandedHeight), maximumExpandedHeight)
        )
    }

    /// Kept for the places that only need a nominal size.
    static let expandedSize = CGSize(width: expandedWidth, height: 320)

    /// Transparent margin between the card and the edge of its window.
    ///
    /// The card used to fill its window exactly, which quietly made two
    /// things impossible: a shadow drawn in SwiftUI was clipped away
    /// entirely, and lifting the card to meet a drag only cropped its edges
    /// instead of growing it. Both effects were being drawn and then thrown
    /// away by the window bounds. This is the room they need.
    static let shadowPadding: CGFloat = 22

    /// The window a card of this state needs — the card plus its margin.
    static func windowSize(expanded: Bool, itemCount: Int = 0) -> CGSize {
        let card = size(expanded: expanded, itemCount: itemCount)
        return CGSize(
            width: card.width + shadowPadding * 2,
            height: card.height + shadowPadding * 2
        )
    }

    // Both came down: the card was rounder than the real one, which on a
    // small panel reads as soft rather than crisp.
    static let collapsedCornerRadius: CGFloat = 19
    static let expandedCornerRadius: CGFloat = 16

    /// Both smaller and more recessed than they were: side by side the
    /// real shelf's corner controls sit back into the glass rather than
    /// riding on top of it.
    static let circleButtonDiameter: CGFloat = 26

    static func size(expanded: Bool, itemCount: Int = 0) -> CGSize {
        expanded ? expandedSize(itemCount: itemCount) : collapsedSize
    }

    static func cornerRadius(expanded: Bool) -> CGFloat {
        expanded ? expandedCornerRadius : collapsedCornerRadius
    }
}

/// The round control in a shelf's corner: close, the actions chevron, the
/// grid and list switches.
///
/// One component rather than a modifier each of them composes, because they
/// were each building their own circle and each answering the pointer
/// slightly differently — and a `Menu` cannot use a `ButtonStyle` at all,
/// which is why the chevron ended up with no cursor while the close button
/// beside it had one.
///
/// **Nothing here scales.** Hover feedback used to grow the control 5%,
/// which is a web habit: AppKit controls answer the pointer by changing
/// their *fill*, not their size. On a `Menu` the growth also nudged the
/// glyph off centre, so the icon appeared to shift and resize rather than
/// the button lighting up — which reads as a bug, because a control that
/// moves when you approach it is one you have to aim at twice.
struct ShelfCircleChrome: ViewModifier {
    /// Passed in rather than detected here.
    ///
    /// A `Menu` wraps its label in an AppKit control that handles its own
    /// mouse tracking, so a SwiftUI `.onHover` *inside* the label never
    /// fires. Detection has to happen at the level that actually receives
    /// the pointer; only the appearance lives here.
    let isHovered: Bool

    func body(content: Content) -> some View {
        content
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(.primary.opacity(isHovered ? 0.95 : 0.6))
            .frame(width: ShelfMetrics.circleButtonDiameter, height: ShelfMetrics.circleButtonDiameter)
            .background(
                Circle()
                    .fill(ShelfInk.recessed(isHovered ? 0.34 : 0.22))
                    .overlay(
                        Circle().strokeBorder(
                            ShelfInk.raised(isHovered ? 0.18 : 0.08),
                            lineWidth: 0.5
                        )
                    )
            )
            .contentShape(Circle())
            .animation(Motion.snappy, value: isHovered)
    }
}

extension View {
    /// The round chrome a shelf's corner controls wear.
    ///
    /// A modifier rather than a container, because *where* it is applied has
    /// to differ per control and only the caller knows which. On a `Button`
    /// it wraps the glyph inside the label; on a `Menu` it has to go
    /// **outside** the whole thing — a borderless-button Menu lays its label
    /// out itself and a background drawn inside it never appears at all.
    ///
    /// That is not a guess: it was written down when this was first built,
    /// then broken by folding the circle into a shared container view, which
    /// left the actions chevron with no circle and, with nothing to give it
    /// a size, no alignment with the close button opposite either.
    func shelfCircleChrome(isHovered: Bool) -> some View {
        modifier(ShelfCircleChrome(isHovered: isHovered))
    }
}

/// Tracks the pointer and sets the cursor.
///
/// Kept separate from the chrome above so it can be applied at whichever
/// level actually sees the mouse — outside a `Menu`, on the `Button` itself
/// for everything else.
struct ShelfPointerTracking: ViewModifier {
    @Binding var isHovered: Bool

    func body(content: Content) -> some View {
        content.onHover { hovering in
            isHovered = hovering
            // On a panel that never takes focus, the cursor is the clearest
            // signal a thing can be clicked.
            if hovering {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
    }
}

extension View {
    func shelfPointer(_ isHovered: Binding<Bool>) -> some View {
        modifier(ShelfPointerTracking(isHovered: isHovered))
    }
}

/// Press feedback for the shelf's smaller controls — the ones on items
/// rather than in the corners: a dip and a cursor, never a resize.
///
/// Nothing scales here either. A control that grows when the pointer
/// arrives is one you end up aiming at twice, and it is not how any native
/// Mac control behaves.
struct ShelfControlStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.5 : 1)
            .animation(Motion.snappy, value: configuration.isPressed)
    }
}

/// One of the shelf's round chrome buttons.
struct CircleGhostButton: View {
    let systemName: String
    let help: LocalizedStringKey
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .shelfCircleChrome(isHovered: isHovered)
        }
        .buttonStyle(ShelfControlStyle())
        .shelfPointer($isHovered)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The grab bar centred at the top of the shelf.
///
/// `WindowDragHandle` is attached via `.background(...)` of a concretely
/// sized view on purpose — an `NSViewRepresentable` with no intrinsic
/// content size and an unconstrained frame throws off the hosting view's
/// fitting-size calculation.
struct ShelfGrabHandle: View {
    @State private var isHovered = false

    /// The shelf's own colour, if it has one — Dropover's indicator, drawn
    /// on the one piece of chrome that is already at the top of every shelf.
    /// A pinned shelf stays put while you work elsewhere, so several can be
    /// on screen at once, and this is what tells them apart from across the
    /// desk.
    var indicator: Color?

    /// How tall a strip across the top of the shelf drags the window.
    private static let stripHeight: CGFloat = 26

    /// How far the strip stops short of each side.
    ///
    /// The close button and the actions menu live in those corners, and the
    /// strip is drawn *behind* them — but a strip that reached the edges
    /// would still swallow their clicks, which is exactly what widening it
    /// did the first time. It stops clear of both.
    private static let clearanceForCornerButtons: CGFloat =
        ShelfMetrics.circleButtonDiameter + 12

    var body: some View {
        ZStack {
            // The thing you actually grab. Nothing is drawn over it that can
            // take a click.
            WindowDragHandle()
                .onHover { hovering in
                    isHovered = hovering
                    if hovering {
                        NSCursor.openHand.push()
                    } else {
                        NSCursor.pop()
                    }
                }

            // The thing you see. Decoration only — it must never intercept
            // the press that starts the drag.
            Capsule()
                .fill(indicator ?? Color.primary.opacity(isHovered ? 0.45 : 0.22))
                .frame(width: indicatorWidth, height: 5)
                .shadow(color: (indicator ?? .clear).opacity(0.5), radius: 4)
                .allowsHitTesting(false)
        }
        .frame(height: Self.stripHeight)
        .padding(.horizontal, Self.clearanceForCornerButtons)
        .animation(Motion.control, value: isHovered)
        .animation(Motion.control, value: indicator)
        .help("Drag to move the shelf")
        .accessibilityLabel("Move shelf")
    }

    /// A coloured handle is a little wider, so the colour is readable from
    /// across the screen rather than being a dash.
    private var indicatorWidth: CGFloat {
        if isHovered { return 52 }
        return indicator == nil ? 40 : 48
    }
}

/// The footer pill that expands the shelf into its detail view.
struct ShelfSummaryPill: View {
    @State private var isHovered = false

    let title: String
    let action: () -> Void

    /// What fits in the collapsed card beside the chevron, with the card's
    /// rounded corners still clear of the pill.
    private static let maxTitleWidth: CGFloat = 96

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                // Scrolls when it doesn't fit, as Dropover's does — a
                // shelf's name is easily longer than a 156pt card, and an
                // ellipsis hid exactly the part that told shelves apart.
                MarqueeText(text: title, font: .system(size: 12, weight: .medium), maxWidth: Self.maxTitleWidth)
                    // The label changes as items land ("2 Images" → "3
                    // Images"). It used to be given a new identity on every
                    // change, so SwiftUI replaced the whole pill and slid the
                    // old text out while the new one slid in — which read as
                    // a marquee scrolling across the shelf. The digits are
                    // the only part that changes, so only they animate.
                    .contentTransition(.numericText())
                    .animation(Motion.control, value: title)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
            }
            .foregroundColor(.primary.opacity(isHovered ? 0.9 : 0.6))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(ShelfInk.raised(isHovered ? 0.14 : 0.07)))
            .contentShape(Capsule())
            .animation(Motion.snappy, value: isHovered)
            .onHover { hovering in
                isHovered = hovering
                if hovering {
                    NSCursor.pointingHand.push()
                } else {
                    NSCursor.pop()
                }
            }
        }
        .buttonStyle(ShelfControlStyle())
        .help("Show every item")
        .accessibilityLabel("\(title), show every item")
    }
}
