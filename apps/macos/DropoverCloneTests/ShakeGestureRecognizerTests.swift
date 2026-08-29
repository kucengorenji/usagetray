@testable import DropoverClone
import XCTest

/// Drives ShakeGestureRecognizer with synthetic position/timestamp samples
/// — it's deliberately AppKit-free, so no real mouse events or a running
/// app are needed to exercise the actual shake-detection algorithm.
final class ShakeGestureRecognizerTests: XCTestCase {
    func testFastLeftRightShakeTriggers() {
        let recognizer = ShakeGestureRecognizer()
        var t: TimeInterval = 0
        var x: CGFloat = 0
        var results: [Bool] = []

        for dx: CGFloat in [20, -20, 20, -20, 20] {
            x += dx
            t += 0.01 // 20pt / 10ms = 2000pt/s, comfortably above minSpeed
            results.append(recognizer.feed(position: CGPoint(x: x, y: 0), timestamp: t))
        }

        XCTAssertTrue(results.contains(true), "a fast back-and-forth shake should trigger")
    }

    func testSlowDeliberateDragNeverTriggers() {
        let recognizer = ShakeGestureRecognizer()
        var t: TimeInterval = 0
        var x: CGFloat = 0
        var results: [Bool] = []

        for dx: CGFloat in [20, -20, 20, -20, 20] {
            x += dx
            t += 0.5 // 20pt / 500ms = 40pt/s, well under minSpeed
            results.append(recognizer.feed(position: CGPoint(x: x, y: 0), timestamp: t))
        }

        XCTAssertFalse(results.contains(true), "a slow deliberate drag (e.g. a slider) must not be mistaken for a shake")
    }

    func testVerticalShakeTriggersJustLikeHorizontal() {
        // The original detector only ever looked at horizontal movement;
        // this is what verifies the 2D dot-product rewrite actually fixed that.
        let recognizer = ShakeGestureRecognizer()
        var t: TimeInterval = 0
        var y: CGFloat = 0
        var results: [Bool] = []

        for dy: CGFloat in [20, -20, 20, -20, 20] {
            y += dy
            t += 0.01
            results.append(recognizer.feed(position: CGPoint(x: 0, y: y), timestamp: t))
        }

        XCTAssertTrue(results.contains(true))
    }

    func testCooldownPreventsImmediateRetrigger() {
        let recognizer = ShakeGestureRecognizer()
        var t: TimeInterval = 0
        var x: CGFloat = 0
        var fireCount = 0

        for _ in 0 ..< 3 {
            for dx: CGFloat in [20, -20, 20, -20, 20] {
                x += dx
                t += 0.01
                if recognizer.feed(position: CGPoint(x: x, y: 0), timestamp: t) {
                    fireCount += 1
                }
            }
        }

        XCTAssertEqual(fireCount, 1, "repeating the same shake pattern within the cooldown window should only fire once")
    }

    func testShakeCanFireAgainAfterCooldownElapses() {
        let recognizer = ShakeGestureRecognizer()
        var t: TimeInterval = 0
        var x: CGFloat = 0
        var fireCount = 0

        func performShake() {
            for dx: CGFloat in [20, -20, 20, -20, 20] {
                x += dx
                t += 0.01
                if recognizer.feed(position: CGPoint(x: x, y: 0), timestamp: t) {
                    fireCount += 1
                }
            }
        }

        performShake()
        t += 2.0 // past the default 1.5s cooldown
        performShake()

        XCTAssertEqual(fireCount, 2)
    }

    func testCooldownDoesNotHandTheNextGestureAFreeReversal() {
        var configuration = ShakeGestureRecognizer.Configuration.default
        configuration.requiredReversals = 3
        let recognizer = ShakeGestureRecognizer(configuration: configuration)

        // A full shake, ending in cooldown.
        var time: TimeInterval = 0
        var x: CGFloat = 0
        var didFire = false
        for step in 0 ..< 8 {
            x += step.isMultiple(of: 2) ? 40 : -40
            time += 0.02
            didFire = recognizer.feed(position: CGPoint(x: x, y: 0), timestamp: time) || didFire
        }
        XCTAssertTrue(didFire, "precondition: the first gesture should have fired")

        // One move during the cooldown, pointing left.
        time += 0.1
        x -= 40
        XCTAssertFalse(recognizer.feed(position: CGPoint(x: x, y: 0), timestamp: time))

        // Cooldown over. Two reversals is one short of a shake — it must not
        // be topped up by that stale pre-cooldown direction.
        time += configuration.cooldown
        for step in 0 ..< 3 {
            x += step.isMultiple(of: 2) ? 40 : -40
            time += 0.02
            XCTAssertFalse(
                recognizer.feed(position: CGPoint(x: x, y: 0), timestamp: time),
                "a direction from before the cooldown must not count toward the next shake"
            )
        }
    }

    func testIdleGapResetsTheReversalStreak() {
        let recognizer = ShakeGestureRecognizer()
        var t: TimeInterval = 0
        var x: CGFloat = 0

        // Two reversals, then a long pause, then only one more reversal —
        // should NOT trigger, since the streak reset during the pause.
        for dx: CGFloat in [20, -20, 20] {
            x += dx
            t += 0.01
            recognizer.feed(position: CGPoint(x: x, y: 0), timestamp: t)
        }

        t += 1.0 // exceeds idleResetInterval (0.4s)

        x -= 20
        t += 0.01
        let result = recognizer.feed(position: CGPoint(x: x, y: 0), timestamp: t)

        XCTAssertFalse(result)
    }
}
