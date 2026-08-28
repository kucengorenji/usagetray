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
        .buttonStyle(.plain)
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
    var body: some View {
        Capsule()
            .fill(Color.secondary.opacity(0.35))
            .frame(width: 38, height: 5)
            .padding(.vertical, 6)
            .padding(.horizontal, 20)
            .background(WindowDragHandle())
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
        .buttonStyle(.plain)
        .help("Show every item")
    }
}
