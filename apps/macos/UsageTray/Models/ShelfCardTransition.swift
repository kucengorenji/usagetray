import AppKit
import SwiftUI

/// Collapsing and expanding a shelf — and an open shelf growing a row —
/// animated as a mask over a still card, not as a window or a view being
/// resized.
///
/// Two earlier versions each fixed one thing and left another:
///
/// - Animating the **window's frame** reflowed the detail grid on every
///   frame (columns jumping from one to three as it widened), on a bezier
///   that disagreed with the crossfade's spring.
/// - Animating the **card's frame** in SwiftUI stopped the reflow, but
///   resized the glass `NSView` behind it on every frame. Liquid Glass
///   renders asynchronously, so its edge trailed the card by a frame —
///   the shake and flicker — and a burst of added files restarted the
///   transition once per file.
///
/// Now nothing that is an `NSView` changes size while anything moves:
///
/// 1. The window grows at once (and invisibly) to hold the card both as it
///    is and as it will be. The backdrop is laid out once at that combined
///    size — the *canvas* — and stays still.
/// 2. One spring moves the card's *frame*, which is only a mask and a
///    translation: a rounded rectangle revealing or hiding the still
///    backdrop, and the contents, laid out once at their final size,
///    sliding with its top edge. Both are GPU work.
/// 3. Once it has settled, the window and canvas shrink to the card in a
///    single screen update, and only if they are actually larger.
extension ManagedShelf {
    func animateCard(to size: CGSize) {
        guard let panel else { return }
        let transition = UUID()
        cardTransition = transition

        guard panel.isVisible, !Motion.isReduced else {
            // Nothing to watch: land at the end state directly.
            let card = panel.cardRect(ofSize: size, growingFrom: currentCardOnScreen(in: panel))
            withTransaction(Transaction(animation: nil)) {
                cardFrameInWindow = nil
                cardCanvasInWindow = nil
            }
            panel.setFrame(FloatingPanel<ShelfView>.windowFrame(holdingCard: card), display: panel.isVisible)
            return
        }

        let from = currentCardOnScreen(in: panel)
        let to = panel.cardRect(ofSize: size, growingFrom: from)
        let canvas = (cardCanvasInWindow.map { Self.screenRect($0, in: panel.frame) } ?? from).union(from).union(to)
        let window = panel.frame.union(FloatingPanel<ShelfView>.windowFrame(holdingCard: canvas))

        // 1. Room for both, with the card pinned exactly where it is and the
        // backdrop laid out at its full extent.
        let pin = {
            withTransaction(Transaction(animation: nil)) {
                self.cardFrameInWindow = Self.rect(from, in: window)
                self.cardCanvasInWindow = Self.rect(canvas, in: window)
            }
        }
        if window != panel.frame {
            panel.setFrameInvisibly(window, relayout: pin)
        } else if cardFrameInWindow == nil || cardCanvasInWindow != Self.rect(canvas, in: window) {
            // Only the canvas grows; the pinned card, mid-spring or not,
            // is left alone so a burst of arrivals never restarts it.
            if cardFrameInWindow == nil {
                pin()
            } else {
                withTransaction(Transaction(animation: nil)) {
                    cardCanvasInWindow = Self.rect(canvas, in: window)
                }
            }
        }

        // 2. The card moves — on the next turn, so step 1 has been drawn and
        // the spring starts from there rather than from the old layout.
        DispatchQueue.main.async { [weak self] in
            guard let self, cardTransition == transition else { return }
            withAnimation(Motion.shelfResize) {
                self.cardFrameInWindow = Self.rect(to, in: window)
            }
        }

        // 3. Settled: window and canvas fit the card again.
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.shelfResizeSettle) { [weak self] in
            self?.settleCard(after: transition)
        }
    }

    /// Worked out from where the window is *then*, in case it was moved or
    /// re-shown meanwhile, and a no-op for a transition since superseded.
    private func settleCard(after transition: UUID) {
        guard cardTransition == transition, let panel else { return }
        cardTransition = nil
        guard let card = cardFrameInWindow.map({ Self.screenRect($0, in: panel.frame) }) else { return }
        let fitted = FloatingPanel<ShelfView>.windowFrame(holdingCard: card)
        let unpin = {
            withTransaction(Transaction(animation: nil)) {
                self.cardFrameInWindow = nil
                self.cardCanvasInWindow = nil
            }
        }
        if fitted == panel.frame {
            // Already the right size: nothing on screen changes size.
            unpin()
        } else {
            panel.setFrameInvisibly(fitted, relayout: unpin)
        }
    }

    /// Where the card is now, in screen coordinates — pinned mid-transition,
    /// or filling the window inside its margin.
    private func currentCardOnScreen(in panel: FloatingPanel<ShelfView>) -> NSRect {
        guard let pinned = cardFrameInWindow else { return panel.cardFrame }
        return Self.screenRect(pinned, in: panel.frame)
    }

    /// A screen rect (bottom-left origin) as a rect in a window's content,
    /// top-left origin — SwiftUI's coordinates.
    static func rect(_ screen: NSRect, in window: NSRect) -> CGRect {
        CGRect(x: screen.minX - window.minX, y: window.maxY - screen.maxY, width: screen.width, height: screen.height)
    }

    /// The inverse of `rect(_:in:)`.
    static func screenRect(_ rect: CGRect, in window: NSRect) -> NSRect {
        NSRect(x: window.minX + rect.minX, y: window.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
}
