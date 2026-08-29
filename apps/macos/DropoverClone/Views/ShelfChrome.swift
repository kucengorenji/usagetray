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
    static let expandedSize = CGSize(width: 520, height: 420)

    /// Transparent margin between the card and the edge of its window.
    ///
    /// The card used to fill its window exactly, which quietly made two
    /// things impossible: a shadow drawn in SwiftUI was clipped away
    /// entirely, and lifting the card to meet a drag only cropped its edges
    /// instead of growing it. Both effects were being drawn and then thrown
    /// away by the window bounds. This is the room they need.
    static let shadowPadding: CGFloat = 22

    /// The window a card of this state needs — the card plus its margin.
    static func windowSize(expanded: Bool) -> CGSize {
        let card = size(expanded: expanded)
        return CGSize(
            width: card.width + shadowPadding * 2,
            height: card.height + shadowPadding * 2
        )
    }

    static let collapsedCornerRadius: CGFloat = 26
    static let expandedCornerRadius: CGFloat = 20

    static let circleButtonDiameter: CGFloat = 30

    static func size(expanded: Bool) -> CGSize {
        expanded ? expandedSize : collapsedSize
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
            .foregroundColor(.secondary)
            .frame(width: ShelfMetrics.circleButtonDiameter, height: ShelfMetrics.circleButtonDiameter)
            .background(Circle().fill(Color.primary.opacity(0.07)))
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
            .scaleEffect(configuration.isPressed ? 0.92 : (isHovered ? 1.04 : 1))
            .opacity(pressedOpacity(configuration.isPressed))
            .animation(Motion.control, value: configuration.isPressed)
            .animation(Motion.control, value: isHovered)
            .onHover { hovering in
                isHovered = hovering
            }
    }

    private func pressedOpacity(_ isPressed: Bool) -> Double {
        guard isPressed else { return 1 }
        return isFilled ? 0.7 : 1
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

    var body: some View {
        Capsule()
            .fill(Color.secondary.opacity(isHovered ? 0.6 : 0.35))
            .frame(width: isHovered ? 46 : 38, height: 5)
            .padding(.vertical, 6)
            .padding(.horizontal, 20)
            .background(WindowDragHandle())
            .animation(Motion.control, value: isHovered)
            .onHover { isHovered = $0 }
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
