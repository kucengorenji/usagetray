import AppKit
import SwiftUI

/// Parking a shelf against the side of the screen.
///
/// Split out of `FloatingPanel`, which is otherwise one long file about
/// showing and hiding a panel: docking is its own subject, and none of it
/// needs the `@objc` members that have to stay in the class body.
extension FloatingPanel {
    /// Parks the shelf against an edge and slides it there.
    func dock(to edge: ShelfDock.Edge) {
        guard let visibleFrame = screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        animate(to: dockOrigin(edge: edge, retracted: false, screenFrame: visibleFrame))
    }

    /// Slides a docked shelf mostly off screen, leaving a strip to grab.
    func retract(to edge: ShelfDock.Edge) {
        guard let visibleFrame = screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        animate(to: dockOrigin(edge: edge, retracted: true, screenFrame: visibleFrame))
    }

    /// Docking positions the card against the edge; the window sits back by
    /// its transparent margin so the card itself lands flush.
    private func dockOrigin(edge: ShelfDock.Edge, retracted: Bool, screenFrame: NSRect) -> NSPoint {
        let padding = ShelfMetrics.shadowPadding
        let card = cardFrame
        let origin = retracted
            ? ShelfDock.retractedOrigin(edge: edge, panelSize: card.size, currentOrigin: card.origin, screenFrame: screenFrame)
            : ShelfDock.dockedOrigin(edge: edge, panelSize: card.size, currentOrigin: card.origin, screenFrame: screenFrame)
        return NSPoint(x: origin.x - padding, y: origin.y - padding)
    }

    private func animate(to origin: NSPoint) {
        Motion.animate(Motion.dock) { _ in
            animator().setFrameOrigin(origin)
        }
    }

    /// The frame the shelf occupies while retracted, for hit-testing the
    /// pointer against the strip that's left showing.
    func retractedFrame(for edge: ShelfDock.Edge) -> NSRect? {
        guard let visibleFrame = screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return nil }
        let card = cardFrame
        let origin = ShelfDock.retractedOrigin(
            edge: edge,
            panelSize: card.size,
            currentOrigin: card.origin,
            screenFrame: visibleFrame
        )
        return NSRect(origin: origin, size: card.size)
    }
}
