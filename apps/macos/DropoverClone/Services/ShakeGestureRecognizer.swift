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

        guard let previous else { return false }

        let dt = timestamp - previousTimestamp
        guard dt > 0 else { return false }

        if dt > configuration.idleResetInterval {
            reversals = 0
            lastDirection = nil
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
            return false
        }

        let dx = position.x - previous.x
        let dy = position.y - previous.y
        let distance = (dx * dx + dy * dy).squareRoot()
        guard distance >= configuration.minDistance else { return false }

        let speed = distance / CGFloat(dt)
        guard speed >= configuration.minSpeed else { return false }

        let direction = CGVector(dx: dx / distance, dy: dy / distance)
        let previousDirection = lastDirection
        lastDirection = direction

        guard let last = previousDirection else { return false }

        let dot = last.dx * direction.dx + last.dy * direction.dy
        guard dot < 0 else { return false }

        reversals += 1
        guard reversals >= configuration.requiredReversals else { return false }

        reversals = 0
        lastDirection = nil
        cooldownUntil = timestamp + configuration.cooldown
        return true
    }
}
