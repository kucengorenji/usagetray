import CoreGraphics
import Foundation

/// Pure, testable shake-gesture recognizer.
///
/// Feed it cursor position/timestamp samples and it reports when a shake was
/// seen. Kept free of AppKit on purpose so it can be driven by recorded
/// traces (`ShakeTrace`) instead of live mouse events.
///
/// ## What a shake is, as measured
///
/// The thresholds here are not guesses. They come from twelve gestures
/// recorded on a real Mac and replayed (`design.md` §10.6) — two shakes and
/// ten pieces of ordinary work that must stay silent.
///
/// The previous version counted *samples*: each pair of consecutive events
/// had to clear a distance and a speed gate, and three direction changes in
/// any amount of time meant a shake. Both halves were wrong.
///
/// **Per-sample thresholds are secretly per-device.** A 12 pt gap between
/// consecutive events demands 12 × the polling rate in points per second —
/// 720 pt/s at 60 Hz, 1500 pt/s at 125 Hz. The same physical gesture passed
/// or failed depending on the mouse. The recorded corpus alone spans 36…80
/// events/s, so this was unstable even on one machine.
///
/// **Three reversals with no time bound is not a shake.** `idleReset` only
/// fired when two consecutive samples were 0.4 s apart, which during a
/// continuous drag never happens — so the count accumulated across seconds
/// and any drag that wandered enough eventually reached three. Dragging a
/// window summoned a shelf.
///
/// What actually separates the two, from the recordings:
///
/// | | median stroke | reversals in 0.6 s |
/// |---|---|---|
/// | brisk shake | 165 pt | 7 |
/// | gentle shake | 140 pt | 3 |
/// | window drag | 1255…2102 pt | ≤2 |
/// | Finder drag | 305…551 pt | ≤2 |
/// | slow drag | 183 pt | 2 |
///
/// A shake oscillates *in place*: short arms, packed tightly in time. A drag
/// travels: long arms, spread out. So this counts **direction reversals that
/// end a stroke of plausible length, inside a short window** — and works in
/// strokes rather than samples, which is what makes it independent of how
/// often the device reports.
final class ShakeGestureRecognizer {
    struct Configuration {
        /// Raw movement accumulates until it reaches this before a direction
        /// is taken from it. This is what buys device independence: at
        /// 1000 Hz it takes many samples to travel 6 pt and at 60 Hz it takes
        /// one, but either way a direction is sampled every 6 pt of travel.
        var directionQuantum: CGFloat = 6

        /// A completed stroke shorter than this is jitter, not an arm of a
        /// shake. Well under the 140 pt median of the gentlest recorded
        /// shake.
        var minStrokeLength: CGFloat = 25

        /// A completed stroke longer than this is travel, not oscillation.
        /// Sits between the shakes (140…165 pt) and every recorded drag
        /// (305…2102 pt).
        var maxStrokeLength: CGFloat = 400

        /// How sharply the direction must change to count as a reversal:
        /// cos > 107°. A curve in a drag doesn't qualify; a turn does.
        var reversalCosine: CGFloat = -0.3

        /// Reversals only count together if they fall inside this window.
        /// This is the bound the old version lacked entirely.
        var window: TimeInterval = 0.6

        /// How many reversals inside that window make a shake. The
        /// sensitivity slider controls exactly this — see
        /// `CursorShakeDetector.requiredReversals(forSensitivity:)`.
        var requiredReversals: Int = 4

        /// Silence after a detected shake, so one gesture can't fire twice.
        var cooldown: TimeInterval = 1.5

        /// A gap longer than this abandons the gesture in progress.
        var idleResetInterval: TimeInterval = 0.4

        static let `default` = Configuration()
    }

    /// Mutable so `CursorShakeDetector.applySensitivity` can tune it live
    /// from Settings without recreating the recognizer (which would also
    /// discard a gesture in progress).
    var configuration: Configuration

    /// What became of the most recent sample.
    ///
    /// Exists so a gesture that doesn't fire can be attributed to a specific
    /// stage rather than reported as "nothing happened" — the absence of
    /// this is what made `design.md` §10 expensive rather than difficult.
    enum SampleOutcome: Equatable {
        case firstSample
        case idleReset
        case coolingDown
        /// Movement so far is under `directionQuantum`; no direction yet.
        case accumulating(CGFloat)
        /// Still travelling the same way.
        case continuedStroke
        /// A reversal, but the stroke it ended was jitter.
        case strokeTooShort(CGFloat)
        /// A reversal, but the stroke it ended was travel, not oscillation.
        case strokeTooLong(CGFloat)
        /// A reversal that counts, and how many are live in the window.
        case reversal(count: Int)
        case fired
    }

    private(set) var lastOutcome: SampleOutcome = .firstSample

    /// The most recently completed stroke, whether or not it counted — the
    /// raw number to compare `minStrokeLength`/`maxStrokeLength` against when
    /// a gesture is being rejected.
    private(set) var lastStrokeLength: CGFloat?

    private var lastPosition: CGPoint?
    private var lastTimestamp: TimeInterval = 0
    /// Raw movement not yet resolved into a direction.
    private var pending = CGVector(dx: 0, dy: 0)
    private var strokeDirection: CGVector?
    private var strokeLength: CGFloat = 0
    /// When each live reversal happened, pruned to `configuration.window`.
    private var reversals: [TimeInterval] = []
    private var cooldownUntil: TimeInterval = 0

    init(configuration: Configuration = .default) {
        self.configuration = configuration
    }

    /// Feed a new cursor sample. Returns `true` exactly on the sample that
    /// completes a shake, then enters cooldown.
    @discardableResult
    func feed(position: CGPoint, timestamp: TimeInterval) -> Bool {
        let previous = lastPosition
        let previousTimestamp = lastTimestamp
        lastPosition = position
        lastTimestamp = timestamp

        guard let previous else {
            lastOutcome = .firstSample
            return false
        }

        let dt = timestamp - previousTimestamp
        guard dt > 0 else {
            lastOutcome = .firstSample
            return false
        }

        if dt > configuration.idleResetInterval {
            abandonGesture()
            lastOutcome = .idleReset
        }

        guard timestamp >= cooldownUntil else {
            abandonGesture()
            lastOutcome = .coolingDown
            return false
        }

        pending.dx += position.x - previous.x
        pending.dy += position.y - previous.y
        let travelled = (pending.dx * pending.dx + pending.dy * pending.dy).squareRoot()

        guard travelled >= configuration.directionQuantum else {
            lastOutcome = .accumulating(travelled)
            return false
        }

        let direction = CGVector(dx: pending.dx / travelled, dy: pending.dy / travelled)
        pending = CGVector(dx: 0, dy: 0)

        lastOutcome = advance(direction: direction, distance: travelled, timestamp: timestamp)
        return lastOutcome == .fired
    }

    /// Extends the current stroke, or closes it and judges the reversal.
    ///
    /// Split from `feed` so the bookkeeping (idle, cooldown, accumulation)
    /// stays separate from the decision.
    private func advance(direction: CGVector, distance: CGFloat, timestamp: TimeInterval) -> SampleOutcome {
        guard let current = strokeDirection else {
            strokeDirection = direction
            strokeLength = distance
            return .continuedStroke
        }

        let dot = current.dx * direction.dx + current.dy * direction.dy
        guard dot < configuration.reversalCosine else {
            strokeLength += distance
            // Nudged rather than replaced, so a gently curving stroke stays
            // one stroke instead of fragmenting into many.
            strokeDirection = midpoint(current, direction)
            return .continuedStroke
        }

        let completed = strokeLength
        lastStrokeLength = completed
        strokeDirection = direction
        strokeLength = distance

        guard completed >= configuration.minStrokeLength else {
            return .strokeTooShort(completed)
        }
        guard completed <= configuration.maxStrokeLength else {
            // Travel, not oscillation — and travelling resets the gesture,
            // otherwise crossing the screen twice would look like a shake.
            reversals.removeAll()
            return .strokeTooLong(completed)
        }

        reversals.append(timestamp)
        reversals.removeAll { timestamp - $0 > configuration.window }

        guard reversals.count >= configuration.requiredReversals else {
            return .reversal(count: reversals.count)
        }

        abandonGesture()
        cooldownUntil = timestamp + configuration.cooldown
        return .fired
    }

    private func abandonGesture() {
        reversals.removeAll()
        strokeDirection = nil
        strokeLength = 0
        pending = CGVector(dx: 0, dy: 0)
    }

    private func midpoint(_ a: CGVector, _ b: CGVector) -> CGVector {
        let sum = CGVector(dx: a.dx + b.dx, dy: a.dy + b.dy)
        let magnitude = (sum.dx * sum.dx + sum.dy * sum.dy).squareRoot()
        guard magnitude > 0 else { return b }
        return CGVector(dx: sum.dx / magnitude, dy: sum.dy / magnitude)
    }
}
