import CoreGraphics
@testable import UsageTray
import XCTest

/// Algebraic properties of the recognizer, driven by synthetic input.
///
/// **These prove nothing about whether the feature works.** That is what
/// `ShakeTraceCorpusTests` is for, and the distinction is the whole lesson of
/// `design.md` §10.3: the version of this file that existed before fed one
/// sample per direction change — a 100 Hz square wave no pointing device
/// produces — and passed with complete confidence while the gesture was
/// unusable. Synthetic input can only confirm the assumptions that built it.
///
/// What remains here are properties that are true by construction and worth
/// pinning: cooldown, idle handling, symmetry between axes. Anything that
/// depends on what a real gesture looks like belongs in the corpus.
@MainActor
final class ShakeGestureRecognizerTests: XCTestCase {
    /// A smooth oscillation of the given amplitude, sampled at `rate`.
    /// Closer to reality than a square wave, and still not evidence.
    private func oscillate(
        into recognizer: ShakeGestureRecognizer,
        amplitude: CGFloat,
        cycles: Double,
        rate: Double = 80,
        period: Double = 0.18,
        startingAt start: TimeInterval = 0,
        vertical: Bool = false
    ) -> (fires: Int, endTime: TimeInterval) {
        var fires = 0
        var t = 0.0
        while t < period * cycles {
            let offset = CGFloat(sin(2 * Double.pi * t / period)) * amplitude / 2
            let point = vertical ? CGPoint(x: 0, y: offset) : CGPoint(x: offset, y: 0)
            if recognizer.feed(position: point, timestamp: start + t) {
                fires += 1
            }
            t += 1.0 / rate
        }
        return (fires, start + t)
    }

    func testAnOscillationOfPlausibleAmplitudeFires() {
        let recognizer = ShakeGestureRecognizer()

        let result = oscillate(into: recognizer, amplitude: 300, cycles: 4)

        XCTAssertGreaterThan(result.fires, 0)
    }

    func testAVerticalOscillationFiresJustLikeAHorizontalOne() {
        // The recognizer works on both axes; this is what pins that.
        let horizontal = oscillate(into: ShakeGestureRecognizer(), amplitude: 300, cycles: 4)
        let vertical = oscillate(into: ShakeGestureRecognizer(), amplitude: 300, cycles: 4, vertical: true)

        XCTAssertEqual(horizontal.fires, vertical.fires)
        XCTAssertGreaterThan(vertical.fires, 0)
    }

    func testTheCooldownSwallowsAnImmediateRepeat() {
        let recognizer = ShakeGestureRecognizer()
        let first = oscillate(into: recognizer, amplitude: 300, cycles: 4)
        XCTAssertEqual(first.fires, 1, "precondition: one gesture, one fire")

        // Straight back into it, well inside the 1.5s cooldown.
        let second = oscillate(into: recognizer, amplitude: 300, cycles: 4, startingAt: first.endTime)

        XCTAssertEqual(second.fires, 0)
    }

    func testAShakeFiresAgainOnceTheCooldownHasElapsed() {
        let recognizer = ShakeGestureRecognizer()
        let first = oscillate(into: recognizer, amplitude: 300, cycles: 4)

        let cooldown = ShakeGestureRecognizer.Configuration.default.cooldown
        let second = oscillate(into: recognizer, amplitude: 300, cycles: 4, startingAt: first.endTime + cooldown + 0.1)

        XCTAssertEqual(first.fires, 1)
        XCTAssertEqual(second.fires, 1)
    }

    /// Rate independence, stated as an algebraic property rather than
    /// measured from a recording — the corpus checks the real version.
    func testTheSameOscillationFiresAtAnyPollingRate() {
        let verdicts = [60.0, 125.0, 500.0, 1000.0].map { rate in
            oscillate(into: ShakeGestureRecognizer(), amplitude: 300, cycles: 4, rate: rate).fires > 0
        }

        XCTAssertTrue(verdicts.allSatisfy { $0 }, "verdicts by rate: \(verdicts)")
    }

    /// Explicit positions rather than the oscillator: resuming an
    /// oscillation mid-phase jumps the cursor, and that jump is itself a
    /// reversal — which would test the harness, not the rule.
    func testALongPauseAbandonsTheGestureInProgress() {
        var configuration = ShakeGestureRecognizer.Configuration.default
        configuration.requiredReversals = 4
        let recognizer = ShakeGestureRecognizer(configuration: configuration)

        var fired = false
        var time = 0.0

        // Three counted reversals — one short of a shake.
        for step in 0 ..< 4 {
            time += 0.05
            fired = recognizer.feed(position: CGPoint(x: step.isMultiple(of: 2) ? 120 : 0, y: 0), timestamp: time) || fired
        }
        XCTAssertFalse(fired, "precondition: three reversals must not be enough")

        // A pause longer than the idle interval, then three more.
        time += configuration.idleResetInterval + 0.1
        for step in 0 ..< 4 {
            time += 0.05
            fired = recognizer.feed(position: CGPoint(x: step.isMultiple(of: 2) ? 120 : 0, y: 0), timestamp: time) || fired
        }

        XCTAssertFalse(fired, "the reversals before the pause must not carry over into the ones after it")
    }
}
