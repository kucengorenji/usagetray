import AppKit

/// Parking a shelf against the side of the screen.
///
/// Dropover's *Dock to Left / Right / Nearest Edge*, with *Snap into place*
/// and *Automatically retract*. The point is a shelf you keep for a while:
/// out of the way, still visible enough to drop onto, and one nudge from
/// coming back.
///
/// Pure geometry, so the rules are testable without a screen or a panel —
/// the same reason `PanelPlacement` is.
enum ShelfDock {
    enum Edge: String, CaseIterable, Identifiable, Codable {
        case left
        case right

        var id: String {
            rawValue
        }

        var displayName: String {
            switch self {
            case .left: String(localized: "Left edge")
            case .right: String(localized: "Right edge")
            }
        }
    }

    /// How much of the shelf stays on screen once retracted. Enough to see
    /// it, grab it, and drop onto it — a shelf you can't hit is just gone.
    static let visibleWhenRetracted: CGFloat = 26

    /// How close to an edge a shelf has to be dragged before it snaps there.
    static let snapDistance: CGFloat = 40

    /// Where a docked shelf sits, extended.
    ///
    /// Vertically it keeps the position it was dragged to, clamped so it
    /// stays fully on screen — docking shouldn't also move it up or down.
    static func dockedOrigin(edge: Edge, panelSize: NSSize, currentOrigin: NSPoint, screenFrame: NSRect) -> NSPoint {
        let x: CGFloat = switch edge {
        case .left: screenFrame.minX
        case .right: screenFrame.maxX - panelSize.width
        }
        let lowest = screenFrame.minY + PanelPlacement.screenMargin
        let highest = screenFrame.maxY - panelSize.height - PanelPlacement.screenMargin
        let y = highest > lowest ? min(max(currentOrigin.y, lowest), highest) : lowest
        return NSPoint(x: x, y: y)
    }

    /// Where a docked shelf sits once it has pulled itself in.
    static func retractedOrigin(edge: Edge, panelSize: NSSize, currentOrigin: NSPoint, screenFrame: NSRect) -> NSPoint {
        let extended = dockedOrigin(edge: edge, panelSize: panelSize, currentOrigin: currentOrigin, screenFrame: screenFrame)
        let hidden = panelSize.width - visibleWhenRetracted
        let x: CGFloat = switch edge {
        case .left: extended.x - hidden
        case .right: extended.x + hidden
        }
        return NSPoint(x: x, y: extended.y)
    }

    /// The edge a shelf dragged to `origin` should snap to, or nil if it was
    /// left somewhere in the middle.
    ///
    /// Measured from the nearest edge of the panel to the nearest edge of the
    /// screen, so a wide shelf and a narrow one snap from the same distance.
    static func snapTarget(panelFrame: NSRect, screenFrame: NSRect) -> Edge? {
        let fromLeft = panelFrame.minX - screenFrame.minX
        let fromRight = screenFrame.maxX - panelFrame.maxX

        guard min(fromLeft, fromRight) <= snapDistance else { return nil }
        return fromLeft <= fromRight ? .left : .right
    }

    /// Which edge is nearer, for "dock to nearest edge" — always answers,
    /// unlike `snapTarget`.
    static func nearestEdge(panelFrame: NSRect, screenFrame: NSRect) -> Edge {
        let fromLeft = panelFrame.midX - screenFrame.minX
        let fromRight = screenFrame.maxX - panelFrame.midX
        return fromLeft <= fromRight ? .left : .right
    }

    /// Whether the pointer is close enough to a retracted shelf to bring it
    /// back out. Generous vertically — you aim at the strip, not at a pixel.
    static func shouldExtend(pointer: NSPoint, retractedFrame: NSRect) -> Bool {
        retractedFrame.insetBy(dx: -4, dy: -8).contains(pointer)
    }
}
