import SwiftUI

extension Motion {
    // The notch's springs, after Alcove's (`design.md` §13.1), with less
    // bounce: every change of size is a big shape moving, and Alcove's
    // wobble read as jitter here. Each move has its own: a hover swells with
    // a hint of spring, growing is near critical, and shrinking keeps just
    // enough spring to land rather than stop.

    /// The notch opening into its panel (`design.md` §13.6): crisp and
    /// near-critically damped so it settles cleanly without lag or bounce.
    static var notch: Animation? {
        isReduced ? nil : .spring(response: 0.30, dampingFraction: 0.96)
    }

    /// Content settles right as the shell opens and clears swiftly before closing
    /// so no inner elements linger while the shell retracts.
    static var notchContentIn: Animation? {
        isReduced ? nil : .easeOut(duration: 0.16).delay(0.02)
    }

    static var notchContentOut: Animation? {
        isReduced ? nil : .easeOut(duration: 0.12)
    }

    /// One tab giving way to another, and the shape following it: snappy and
    /// critically damped so resizing between a small tab and a large one glides.
    static var notchTab: Animation? {
        isReduced ? nil : .spring(response: 0.28, dampingFraction: 0.96)
    }

    /// Going back into the hardware: quick and critically damped so it never
    /// dips past closed or leaves a long asymptotic tail.
    static var notchClose: Animation? {
        isReduced ? nil : .spring(response: 0.25, dampingFraction: 1)
    }

    /// An empty notch swelling under the pointer.
    static var notchHover: Animation? {
        isReduced ? nil : .spring(response: 0.25, dampingFraction: 0.78)
    }

    /// And settling when the pointer leaves.
    static var notchUnhover: Animation? {
        isReduced ? nil : .spring(response: 0.4, dampingFraction: 0.85)
    }

    /// The squash under a press, and back. Quicker than Alcove's (160 / 18,
    /// about 0.5 s): the notch opens on release, so the squash has to land
    /// before a quick click is over.
    static var notchPress: Animation? {
        isReduced ? nil : .spring(response: 0.3, dampingFraction: 0.71)
    }

    /// A QuickPeek dropping open and folding back.
    static var notchQuickPeek: Animation? {
        isReduced ? nil : .spring(response: 0.4, dampingFraction: 0.78)
    }

    static var notchQuickPeekOut: Animation? {
        isReduced ? nil : .spring(response: 0.4, dampingFraction: 0.88)
    }

    /// The closed notch widening for live content and narrowing back.
    static var notchActivityGrow: Animation? {
        isReduced ? nil : .spring(response: 0.5, dampingFraction: 0.86)
    }

    static var notchActivityShrink: Animation? {
        isReduced ? nil : .spring(response: 0.45, dampingFraction: 0.86)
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
