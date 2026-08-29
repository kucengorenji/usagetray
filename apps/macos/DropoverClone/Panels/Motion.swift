import AppKit
import SwiftUI

/// The app's movement, in one place.
///
/// Two reasons it isn't scattered as literals. Durations that differ by a few
/// hundredths read as sloppiness rather than variety, and every one of them
/// has to disappear when the user has asked macOS for less motion — an
/// animation you can't turn off is an accessibility bug, not a flourish.
enum Motion {
    /// Whether the user has asked for reduced motion in System Settings →
    /// Accessibility → Display. Read live: it can change while the app runs.
    static var isReduced: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// A shelf arriving or leaving. Short — it appears mid-drag, and anything
    /// slower is in the way of what the user is actually doing.
    static let appear: TimeInterval = 0.14
    /// Growing between the collapsed card and the detail view.
    static let resize: TimeInterval = 0.18
    /// Sliding to or from a screen edge. A touch slower: it's a bigger
    /// distance, and nobody is waiting on it.
    static let dock: TimeInterval = 0.22

    /// How small a shelf starts before it settles into place. Small enough to
    /// read as arriving rather than as a zoom.
    static let appearScale: CGFloat = 0.94

    /// Runs an AppKit animation at `duration`, or applies it instantly when
    /// motion is reduced.
    static func animate(
        _ duration: TimeInterval,
        timing: CAMediaTimingFunctionName = .easeOut,
        _ body: (NSAnimationContext) -> Void,
        completion: (() -> Void)? = nil
    ) {
        guard !isReduced else {
            // Still has to *happen*, just not gradually — so callers get the
            // same end state either way.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                context.allowsImplicitAnimation = false
                body(context)
            } completionHandler: {
                completion?()
            }
            return
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: timing)
            body(context)
        } completionHandler: {
            completion?()
        }
    }

    /// The SwiftUI counterpart, for content that moves inside a shelf.
    static func swiftUI(_ duration: TimeInterval) -> Animation? {
        isReduced ? nil : .easeOut(duration: duration)
    }

    /// A control acknowledging the pointer or a press. Very short: this has
    /// to feel like the button responding, not like it animating.
    static var control: Animation? {
        isReduced ? nil : .easeOut(duration: 0.11)
    }

    /// How long between one dropped item landing and the next.
    ///
    /// Five files dropped together used to be added in a single runloop turn,
    /// so they all appeared in the same frame — one lump rather than a
    /// handful of things arriving. A short gap turns that into a cascade.
    static let arrivalStagger: TimeInterval = 0.045

    /// Past this many, the rest arrive together. A fifty-file drop taking two
    /// seconds to finish landing would be a worse problem than the one the
    /// stagger solves.
    static let maxStaggeredArrivals = 8

    /// How far the shelf gives when something lands on it.
    static let catchSquash: CGFloat = 0.972

    /// The shelf settling after catching something. Loose enough to overshoot
    /// slightly, which is what reads as weight.
    static var settle: Animation? {
        isReduced ? nil : .spring(response: 0.3, dampingFraction: 0.52)
    }

    /// Items arriving on and leaving a shelf. Slightly springy — things being
    /// dropped somewhere should feel like they landed.
    static var items: Animation? {
        isReduced ? nil : .spring(response: 0.32, dampingFraction: 0.78)
    }
}
