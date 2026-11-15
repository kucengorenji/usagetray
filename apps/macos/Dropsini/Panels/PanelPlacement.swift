import AppKit

/// Where a panel should sit relative to the point it's summoned from, and
/// the geometry that follows from it. A standalone type rather than a nested
/// one so it can hold the shared metrics (a generic class can't have static
/// stored properties) and so the rules stay testable without specialising
/// `FloatingPanel` on some arbitrary content type.
enum PanelPlacement: Equatable {
    /// Alongside the point, never underneath it — for the cursor.
    case beside
    /// Hanging below the point — for the menu bar icon or the notch.
    case below
    /// Pinned to a screen corner, ignoring wherever the gesture happened.
    /// For people who would rather always look in the same place than have
    /// the shelf follow them.
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    /// Middle of the screen.
    case centre

    /// Gap between the anchor point and the panel's nearest edge.
    static let anchorGap: CGFloat = 20
    /// Minimum breathing room between the panel and the screen's edges.
    static let screenMargin: CGFloat = 10

    /// Pure geometry, split out so the placement rules are unit-testable
    /// without a real screen or a live panel.
    ///
    /// `.beside` deliberately puts the panel *next to* the anchor rather than
    /// centred underneath it (what this used to do). The shelf's whole
    /// purpose is to appear mid-drag, and a panel centred on the cursor is
    /// both covered by the drag image — which macOS renders down and to the
    /// right of the pointer — and already under the pointer the instant it
    /// appears, so it flickers straight into its drop-targeted state. Left of
    /// the cursor keeps it clear of the drag image; it mirrors to the right
    /// only when the left side has no room.
    func origin(anchor: NSPoint, panelSize: NSSize, screenFrame: NSRect) -> NSPoint {
        var x: CGFloat
        var y: CGFloat

        switch self {
        case .beside:
            x = anchor.x - Self.anchorGap - panelSize.width
            if x < screenFrame.minX + Self.screenMargin {
                x = anchor.x + Self.anchorGap
            }
            // Vertically centred on the anchor, so the shelf reads as
            // sitting beside the pointer rather than above or below it.
            y = anchor.y - (panelSize.height / 2)

        case .below:
            x = anchor.x - (panelSize.width / 2)
            y = anchor.y - Self.anchorGap - panelSize.height

        // The fixed placements ignore the anchor entirely — that is the
        // point of them. Insets are the screen margin, so a corner shelf
        // sits clear of the menu bar and the Dock rather than against them.
        case .topLeft:
            x = screenFrame.minX + Self.screenMargin
            y = screenFrame.maxY - panelSize.height - Self.screenMargin

        case .topRight:
            x = screenFrame.maxX - panelSize.width - Self.screenMargin
            y = screenFrame.maxY - panelSize.height - Self.screenMargin

        case .bottomLeft:
            x = screenFrame.minX + Self.screenMargin
            y = screenFrame.minY + Self.screenMargin

        case .bottomRight:
            x = screenFrame.maxX - panelSize.width - Self.screenMargin
            y = screenFrame.minY + Self.screenMargin

        case .centre:
            x = screenFrame.midX - (panelSize.width / 2)
            y = screenFrame.midY - (panelSize.height / 2)
        }

        x = Self.clamp(x, min: screenFrame.minX + Self.screenMargin, max: screenFrame.maxX - panelSize.width - Self.screenMargin)
        y = Self.clamp(y, min: screenFrame.minY + Self.screenMargin, max: screenFrame.maxY - panelSize.height - Self.screenMargin)

        return NSPoint(x: x, y: y)
    }

    /// A screen smaller than the panel would give an inverted range, which
    /// `min(max(...))` resolves silently but arbitrarily; pinning to the
    /// lower bound keeps the panel's top-left corner on screen.
    private static func clamp(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
        guard upper > lower else { return lower }
        return Swift.min(Swift.max(value, lower), upper)
    }
}
