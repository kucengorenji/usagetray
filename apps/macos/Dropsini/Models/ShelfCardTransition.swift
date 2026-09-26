import AppKit
import SwiftUI

/// Collapsing and expanding a shelf, animated as the card rather than as
/// its window.
///
/// It used to animate the **window's frame**, with the SwiftUI content
/// filling whatever the window was on each frame. That made the detail
/// grid — adaptive columns — reflow as the window widened, so tiles jumped
/// from one column to two to three mid-animation; the window ran on a
/// bezier while the crossfade ran on a spring, so the two never quite
/// agreed; and the bezier overshot, reflowing everything twice.
///
/// Now the window changes size only when nothing on screen can see it:
///
/// 1. It grows at once to hold both the card as it is and the card as it
///    will be. The extra is transparent, and the card is pinned where it was.
/// 2. The card animates to its new frame on one SwiftUI spring — size,
///    position and corners together, drawn by the GPU. Its contents are
///    laid out at their final size from the start and are revealed by the
///    card rather than reflowed by it.
/// 3. Once the spring has settled, the window shrinks to fit the card,
///    in the same screen update that stops pinning it.
extension ManagedShelf {
    func animateCard(to size: CGSize) {
        guard let panel else { return }
        let transition = UUID()
        cardTransition = transition

        guard panel.isVisible else {
            // Nothing to watch: land at the end state directly.
            let card = panel.cardRect(ofSize: size, growingFrom: currentCardOnScreen(in: panel))
            cardFrameInWindow = nil
            panel.setFrame(FloatingPanel<ShelfView>.windowFrame(holdingCard: card), display: false)
            return
        }

        let from = currentCardOnScreen(in: panel)
        let to = panel.cardRect(ofSize: size, growingFrom: from)
        let window = panel.frame.union(FloatingPanel<ShelfView>.windowFrame(holdingCard: to))

        // 1. Room for both, with the card pinned exactly where it is.
        if window != panel.frame {
            panel.setFrameInvisibly(window) {
                withTransaction(Transaction(animation: nil)) {
                    cardFrameInWindow = Self.rect(from, in: window)
                }
            }
        } else if cardFrameInWindow == nil {
            withTransaction(Transaction(animation: nil)) {
                cardFrameInWindow = Self.rect(from, in: window)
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

        // 3. Settled: the window fits the card again. Worked out from where
        // the window is *then*, in case it was moved or re-shown meanwhile.
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.shelfResizeSettle) { [weak self] in
            guard let self, cardTransition == transition, let panel = self.panel else { return }
            cardTransition = nil
            guard let card = cardFrameInWindow.map({ Self.screenRect($0, in: panel.frame) }) else { return }
            panel.setFrameInvisibly(FloatingPanel<ShelfView>.windowFrame(holdingCard: card)) {
                withTransaction(Transaction(animation: nil)) {
                    self.cardFrameInWindow = nil
                }
            }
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
