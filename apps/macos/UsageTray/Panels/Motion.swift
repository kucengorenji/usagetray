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

    // MARK: - Springs, not durations

    //
    // Everything interactive here used to be `easeOut(duration:)`, and that
    // single choice is most of why the app felt unfinished.
    //
    // A duration curve cannot be interrupted sensibly. Move the pointer
    // quickly across three buttons and each one restarts its 0.11s ease from
    // wherever it happened to be — the eye reads that as stutter, because
    // the motion has no memory of the velocity it already had. A spring is
    // solved from current position *and* current velocity, so an interruption
    // continues rather than restarting. That is the whole difference between
    // motion that feels considered and motion that feels bolted on, and no
    // amount of tuning durations gets there.
    //
    // Three springs, and everything picks one. Response is roughly "how long
    // to settle"; damping below 1 overshoots, which is what reads as weight.

    /// Controls answering the pointer: hover, press, cursor-driven state.
    /// Fast and critically damped — a button that wobbles is a toy.
    static var snappy: Animation? {
        isReduced ? nil : .spring(response: 0.22, dampingFraction: 0.9)
    }

    /// Layout: things resizing, moving, swapping. Slower, because they are
    /// bigger — motion that ignores size reads as everything weighing the
    /// same.
    static var smooth: Animation? {
        isReduced ? nil : .spring(response: 0.36, dampingFraction: 0.86)
    }

    /// Things arriving or being caught.
    ///
    /// Damping was 0.68, which overshoots visibly — and an item that bounces
    /// past its place and comes back is the other half of what read as a web
    /// animation rather than a Mac one. AppKit settles; it doesn't spring.
    /// Just under critical: enough give to have weight, not enough to wobble.
    static var bouncy: Animation? {
        isReduced ? nil : .spring(response: 0.3, dampingFraction: 0.85)
    }

    /// A shelf arriving or leaving. Short — it appears mid-drag, and anything
    /// slower is in the way of what the user is actually doing.
    static let appear: TimeInterval = 0.16
    /// Growing between the collapsed card and the detail view.
    static let resize: TimeInterval = 0.3

    /// The card changing size: collapsed ⇄ expanded, and the open shelf
    /// growing a row. One spring for size, position and corners together,
    /// just under critical — it lands with weight and doesn't wobble.
    ///
    /// A touch of overshoot, on purpose: critically damped, the change read
    /// as the view being swapped; with a little give it reads as the shelf
    /// itself growing and shrinking.
    static var shelfResize: Animation? {
        isReduced ? nil : .spring(response: 0.44, dampingFraction: 0.8)
    }

    /// When the spring above has visibly settled, and the window can shrink
    /// back to fit the card.
    static var shelfResizeSettle: TimeInterval {
        isReduced ? 0 : 0.55
    }

    /// How small a shelf starts before it settles into place.
    static let appearScale: CGFloat = 0.94

    /// A cubic curve that overshoots slightly before settling.
    ///
    /// AppKit window animation only takes a bezier, so it cannot have a real
    /// spring — but control points beyond 1 do overshoot, which is close
    /// enough that a window resizing under a springy card reads as one
    /// movement rather than two systems disagreeing.
    static var windowSpring: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.32, 1.45, 0.6, 1)
    }

    /// Runs an AppKit animation at `duration`, or applies it instantly when
    /// motion is reduced.
    static func animate(
        _ duration: TimeInterval,
        timing: CAMediaTimingFunction? = nil,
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
            context.timingFunction = timing ?? windowSpring
            body(context)
        } completionHandler: {
            completion?()
        }
    }

    /// Kept as the name the views already use for control-level motion.
    static var control: Animation? {
        snappy
    }

    /// How long between one dropped item landing and the next.
    ///
    /// Five files dropped together used to be added in a single runloop turn,
    /// so they all appeared in the same frame — one lump rather than a
    /// handful of things arriving. A short gap turns that into a cascade.
    static let arrivalStagger: TimeInterval = 0.035

    /// Past this many, the rest arrive together. A fifty-file drop taking two
    /// seconds to finish landing would be a worse problem than the one the
    /// stagger solves.
    static let maxStaggeredArrivals = 8

    /// Clearing an open shelf sweeps its items away one after another this
    /// far apart, the first `maxStaggeredClears` of them.
    static let clearStagger: TimeInterval = 0.028
    static let maxStaggeredClears = 10

    /// How far the shelf gives when something lands on it.
    static let catchSquash: CGFloat = 0.972

    /// The shelf settling after catching something. The one place a little
    /// overshoot is right, because it is standing in for weight landing.
    static var settle: Animation? {
        isReduced ? nil : .spring(response: 0.26, dampingFraction: 0.7)
    }

    /// Items arriving on and leaving a shelf. Slightly springy — things being
    /// dropped somewhere should feel like they landed.
    static var items: Animation? {
        bouncy
    }
}
