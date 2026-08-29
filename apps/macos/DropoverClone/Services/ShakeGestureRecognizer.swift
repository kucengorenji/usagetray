import CoreGraphics
import Foundation

/// Pure, testable shake-gesture recognizer.
///
/// Feed it cursor position/timestamp samples and it reports when a shake
/// pattern was seen. Kept free of AppKit/NSEvent on purpose so unit tests can
/// drive it with synthetic points and a fake clock instead of real mouse
/// events.
///
/// A "shake" is a run of rapid direction reversals: each new move is compared
/// to the previous one, and if it points more than 90° away (negative dot
/// product of the unit direction vectors) that counts as a reversal. This
/// works on both axes at once — unlike the original detector, which only
/// ever looked at horizontal movement — so a diagonal or vertical shake is
/// recognized just as well as a left-right one.
final class ShakeGestureRecognizer {
    struct Configuration {
        /// Minimum distance (points) a single move must cover to be considered.
        var minDistance: CGFloat = 12.0
        /// Minimum speed (points/sec) — filters out slow, deliberate moves
        /// (e.g. dragging a slider) that shouldn't build toward a shake.
        var minSpeed: CGFloat = 400.0
        /// A gap longer than this resets the reversal streak.
        var idleResetInterval: TimeInterval = 0.4
        /// Direction reversals required to call it a shake.
        var requiredReversals: Int = 3
        /// Silence period after a detected shake, so one gesture can't fire twice.
        var cooldown: TimeInterval = 1.5

        static let `default` = Configuration()
    }

    /// Mutable so `CursorShakeDetector.applySensitivity` can tune it live
    /// from Settings, without needing to recreate the recognizer (which
    /// would also reset its in-flight reversal-tracking state).
    var configuration: Configuration

    /// What became of the most recent sample.
    ///
    /// Exists so a gesture that doesn't fire can be attributed to a specific
    /// gate rather than reported as "nothing happened". Summoning by shake
    /// passes through twelve stages that all fail identically, and having no
    /// way to tell them apart is what made the failure in `design.md` §10
    /// expensive rather than difficult.
    enum SampleOutcome: Equatable {
        /// Nothing to compare against yet.
        case firstSample
        /// The gap since the previous sample exceeded `idleResetInterval`.
        case idleReset
        /// Still inside the post-gesture cooldown.
        case coolingDown
        /// Moved less than `minDistance` since the previous sample. On a
        /// high-polling-rate device this is the gate that rejects everything
        /// — see `design.md` §10.2.
        case belowMinDistance(CGFloat)
        /// Fast enough to measure, slower than `minSpeed`.
        case belowMinSpeed(CGFloat)
        /// Accepted, but pointing the same way as the previous one.
        case continuedStroke
        /// Accepted and pointing back — a direction change.
        case reversal(count: Int)
        /// Completed the gesture.
        case fired
    }

    private(set) var lastOutcome: SampleOutcome = .firstSample

    /// How far and how fast the most recent measurable sample moved, whether
    /// or not it passed any gate — the raw numbers to compare thresholds
    /// against when a gesture is being rejected.
    struct Measurement: Equatable {
        let distance: CGFloat
        let speed: CGFloat
    }

    private(set) var lastMeasurement: Measurement?

    private var lastPosition: CGPoint?
    private var lastTimestamp: TimeInterval = 0
    private var lastDirection: CGVector?
    private var reversals = 0
    private var cooldownUntil: TimeInterval = 0

    init(configuration: Configuration = .default) {
        self.configuration = configuration
    }

    /// Feed a new cursor sample. Returns `true` exactly on the sample that
    /// completes a shake pattern (fires once per gesture, then enters cooldown).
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
            reversals = 0
            lastDirection = nil
            lastOutcome = .idleReset
        }

        guard timestamp >= cooldownUntil else {
            // Drop the direction history as well as ignoring the sample.
            // Returning early *before* updating `lastDirection` meant the
            // first move accepted once the cooldown expired was compared
            // against a direction from up to `cooldown` seconds earlier —
            // an unrelated move, handed to the next gesture as a free
            // reversal.
            lastDirection = nil
            reversals = 0
            lastOutcome = .coolingDown
            return false
        }

        let delta = CGVector(dx: position.x - previous.x, dy: position.y - previous.y)
        lastOutcome = evaluate(delta: delta, dt: dt, timestamp: timestamp)
        return lastOutcome == .fired
    }

    /// The gates a measurable sample has to clear, in order, each reporting
    /// its own rejection.
    ///
    /// Split from `feed` so the bookkeeping (idle reset, cooldown, position
    /// history) stays separate from the decision — the two were interleaved
    /// in one function that had grown past readable.
    private func evaluate(delta: CGVector, dt: TimeInterval, timestamp: TimeInterval) -> SampleOutcome {
        let distance = (delta.dx * delta.dx + delta.dy * delta.dy).squareRoot()
        let speed = distance / CGFloat(dt)
        // Recorded before any gate, so a rejected sample still reports the
        // numbers it was rejected for.
        lastMeasurement = Measurement(distance: distance, speed: speed)

        guard distance >= configuration.minDistance else {
            return .belowMinDistance(distance)
        }
        guard speed >= configuration.minSpeed else {
            return .belowMinSpeed(speed)
        }

        let direction = CGVector(dx: delta.dx / distance, dy: delta.dy / distance)
        let previousDirection = lastDirection
        lastDirection = direction

        guard let last = previousDirection else {
            return .continuedStroke
        }

        let dot = last.dx * direction.dx + last.dy * direction.dy
        guard dot < 0 else {
            return .continuedStroke
        }

        reversals += 1
        guard reversals >= configuration.requiredReversals else {
            return .reversal(count: reversals)
        }

        reversals = 0
        lastDirection = nil
        cooldownUntil = timestamp + configuration.cooldown
        return .fired
    }
}
