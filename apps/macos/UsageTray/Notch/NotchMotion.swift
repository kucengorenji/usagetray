import SwiftUI

extension Motion {
    // The notch's springs, from Alcove's (`design.md` §13.1). Each move has
    // its own: a hover is bouncy, growing is near critical, and shrinking
    // keeps a little spring so it lands rather than stops.

    /// The notch opening into its panel, and switching tabs. A little
    /// slower than layout, because it is the biggest thing that moves.
    static var notch: Animation? {
        isReduced ? nil : .spring(response: 0.42, dampingFraction: 0.8)
    }

    /// One tab giving way to another: quicker than opening, and settled
    /// before the next shift-scroll step (`NotchTabScroll.pause`) lands.
    static var notchTab: Animation? {
        isReduced ? nil : .spring(response: 0.3, dampingFraction: 0.88)
    }

    /// Going back into the hardware: no wobble at the camera.
    static var notchClose: Animation? {
        isReduced ? nil : .spring(response: 0.38, dampingFraction: 0.88)
    }

    /// An empty notch swelling under the pointer (Alcove: 250 / 14).
    static var notchHover: Animation? {
        isReduced ? nil : .spring(response: 0.4, dampingFraction: 0.45)
    }

    /// And settling when the pointer leaves (200 / 20).
    static var notchUnhover: Animation? {
        isReduced ? nil : .spring(response: 0.44, dampingFraction: 0.71)
    }

    /// The squash under a press, and back. Quicker than Alcove's (160 / 18,
    /// about 0.5 s): the notch opens on release, so the squash has to land
    /// before a quick click is over.
    static var notchPress: Animation? {
        isReduced ? nil : .spring(response: 0.3, dampingFraction: 0.71)
    }

    /// A QuickPeek dropping open (250 / 21) and folding back (250 / 25).
    static var notchQuickPeek: Animation? {
        isReduced ? nil : .spring(response: 0.4, dampingFraction: 0.66)
    }

    static var notchQuickPeekOut: Animation? {
        isReduced ? nil : .spring(response: 0.4, dampingFraction: 0.79)
    }

    /// The closed notch widening for live content (150 / 20) and narrowing
    /// back (175 / 17.5).
    static var notchActivityGrow: Animation? {
        isReduced ? nil : .spring(response: 0.51, dampingFraction: 0.82)
    }

    static var notchActivityShrink: Animation? {
        isReduced ? nil : .spring(response: 0.47, dampingFraction: 0.66)
    }

    /// The spring for one change of phase. `hasActivity` tells a QuickPeek
    /// from a plain hover.
    static func notchMove(from: NotchPhase, to: NotchPhase, hasActivity: Bool) -> Animation? {
        switch (from, to) {
        case (_, .open): notch
        case (.open, _): notchClose
        case (.closed, .peek): hasActivity ? notchQuickPeek : notchHover
        case (.peek, .closed): hasActivity ? notchQuickPeekOut : notchUnhover
        default: notch
        }
    }
}
