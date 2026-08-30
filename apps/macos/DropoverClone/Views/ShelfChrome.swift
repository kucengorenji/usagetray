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
    static let collapsedSize = CGSize(width: 200, height: 200)

    static let expandedWidth: CGFloat = 520
    /// The header, and the padding under the last row.
    private static let expandedChrome: CGFloat = 74
    /// One row of the grid, including its label and the gap below it.
    /// Follows the tile: a 74pt thumbnail, two lines of label, and padding.
    private static let gridRowHeight: CGFloat = 128
    /// Four across, which is what 520 points fits.
    private static let gridColumns = 4
    private static let minimumExpandedHeight: CGFloat = 200
    private static let maximumExpandedHeight: CGFloat = 480

    /// The expanded shelf is as tall as what it holds.
    ///
    /// It used to be a flat 520x420 whatever was on it, so four items left
    /// most of the card empty — a large pane of dark glass with a strip of
    /// content at the top, which is nothing like the real thing and reads as
    /// a window that failed to lay out. Dropover sizes to its contents, and
    /// a shelf holding two things should look like it holds two things.
    static func expandedSize(itemCount: Int) -> CGSize {
        let rows = max(1, Int(ceil(Double(itemCount) / Double(gridColumns))))
        let wanted = expandedChrome + CGFloat(rows) * gridRowHeight
        return CGSize(
            width: expandedWidth,
            height: min(max(wanted, minimumExpandedHeight), maximumExpandedHeight)
        )
    }

    /// Kept for the places that only need a nominal size.
    static let expandedSize = CGSize(width: expandedWidth, height: 420)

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
    static let collapsedCornerRadius: CGFloat = 22
    static let expandedCornerRadius: CGFloat = 17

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

extension View {
    /// The circular, low-contrast chrome Dropover uses for the shelf's own
    /// controls. A modifier rather than a `ButtonStyle` so `Menu` labels can
    /// wear it too.
    func circleGhostChrome() -> some View {
        font(.system(size: 12, weight: .semibold))
            .foregroundColor(.primary.opacity(0.62))
            .frame(width: ShelfMetrics.circleButtonDiameter, height: ShelfMetrics.circleButtonDiameter)
            .background(
                Circle()
                    .fill(Color.black.opacity(0.22))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
            )
            .contentShape(Circle())
    }
}

/// The press-and-hover behaviour every control on a shelf shares.
///
/// Nothing here had any: `.buttonStyle(.plain)` throughout, so a button gave
/// no sign it was under the pointer and none that it had been pressed. On a
/// floating panel that never takes focus, that feedback is the only thing
/// telling you the click landed.
///
/// Deliberately restrained. The shelf appears mid-drag over whatever the
/// user is really doing, so its controls should acknowledge a press, not
/// perform.
struct ShelfControlStyle: ButtonStyle {
    /// Filled controls dim on press; ghost ones brighten. Same gesture,
    /// opposite direction, because they start at opposite weights.
    var isFilled = false

    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // 1.08 was enough to nudge neighbouring chrome around. A
            // control should acknowledge the pointer without disturbing what
            // is next to it.
            .scaleEffect(configuration.isPressed ? 0.93 : (isHovered ? 1.05 : 1))
            .opacity(pressedOpacity(configuration.isPressed))
            .animation(Motion.control, value: configuration.isPressed)
            .animation(Motion.control, value: isHovered)
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovered = hovering
                // These are buttons on a panel that never takes focus, so
                // the cursor is the clearest signal they can be clicked at
                // all. There was none before.
                if hovering {
                    NSCursor.pointingHand.push()
                } else {
                    NSCursor.pop()
                }
            }
    }

    private func pressedOpacity(_ isPressed: Bool) -> Double {
        if isPressed {
            return isFilled ? 0.65 : 0.55
        }
        return isHovered ? 1 : 0.82
    }
}

/// The pointer feedback every round control on a shelf shares.
///
/// A `Menu` is not a `Button`, so `ShelfControlStyle` never touched the
/// actions chevron — and it was the one control on the shelf with no cursor
/// and no reaction to the pointer at all, while the close button beside it
/// had both. Split out as a modifier so anything can wear it, whatever it
/// happens to be built from.
struct ShelfControlHover: ViewModifier {
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(isHovered ? 1.05 : 1)
            .opacity(isHovered ? 1 : 0.82)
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
}

extension View {
    func shelfControlHover() -> some View {
        modifier(ShelfControlHover())
    }
}

/// One of the shelf's round chrome buttons.
struct CircleGhostButton: View {
    let systemName: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .circleGhostChrome()
        }
        .buttonStyle(ShelfControlStyle(isFilled: true))
        .help(help)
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

    /// How tall a strip across the top of the shelf drags the window.
    private static let stripHeight: CGFloat = 30

    /// How far the strip stops short of each side.
    ///
    /// The close button and the actions menu live in those corners, and the
    /// strip is drawn *behind* them — but a strip that reached the edges
    /// would still swallow their clicks, which is exactly what widening it
    /// did the first time. It stops clear of both.
    private static let clearanceForCornerButtons: CGFloat =
        ShelfMetrics.circleButtonDiameter + 18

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
                .fill(Color.primary.opacity(isHovered ? 0.45 : 0.22))
                .frame(width: isHovered ? 52 : 40, height: 5)
                .allowsHitTesting(false)
        }
        .frame(height: Self.stripHeight)
        .padding(.horizontal, Self.clearanceForCornerButtons)
        .animation(Motion.control, value: isHovered)
        .help("Drag to move the shelf")
    }
}

/// The footer pill that expands the shelf into its detail view.
struct ShelfSummaryPill: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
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
            .foregroundColor(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
        }
        .buttonStyle(ShelfControlStyle(isFilled: true))
        .help("Show every item")
    }
}
