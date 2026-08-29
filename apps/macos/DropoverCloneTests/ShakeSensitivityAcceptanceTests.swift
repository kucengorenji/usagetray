import CoreGraphics
@testable import DropoverClone
import XCTest

/// The two acceptance criteria for shake that the current recognizer fails
/// (`PRD.md` §7.3 and §7.4). Both are recorded here as expected failures, so
/// the requirement is executable now and turns green the moment Fase 8
/// replaces the sample-based algorithm with a stroke-based one.
///
/// The input is a smooth oscillation sampled at a real device rate — not the
/// square wave the older tests used, which is the caricature that let a dead
/// feature keep a green suite (`design.md` §10.3).
final class ShakeSensitivityAcceptanceTests: XCTestCase {
    /// A realistic shake: peak-to-peak `amplitude`, four brisk cycles,
    /// sampled at `rate` Hz.
    private func fires(amplitude: CGFloat, rate: Double, sensitivity: Double) -> Bool {
        var configuration = ShakeGestureRecognizer.Configuration.default
        configuration.minSpeed = CursorShakeDetector.minSpeed(forSensitivity: sensitivity)
        let recognizer = ShakeGestureRecognizer(configuration: configuration)

        let period = 0.18 // seconds per back-and-forth
        let step = 1.0 / rate
        var t = 0.0
        var fired = false
        while t < period * 4 {
            let x = CGFloat(sin(2 * Double.pi * t / period)) * amplitude / 2
            fired = recognizer.feed(position: CGPoint(x: x, y: 0), timestamp: t) || fired
            t += step
        }
        return fired
    }

    /// Smallest peak-to-peak amplitude, in points, that fires. 0 if none does.
    private func smallestFiringGesture(rate: Double, sensitivity: Double) -> CGFloat {
        stride(from: CGFloat(1), through: 2000, by: 1)
            .first { fires(amplitude: $0, rate: rate, sensitivity: sensitivity) } ?? 0
    }

    /// PRD §7.4 — moving the slider must measurably change the gesture needed.
    ///
    /// It does not. `minDistance` is 12 pt between consecutive *events*, so it
    /// demands `12 × rate` pt/s — 948 pt/s at the 79 Hz this Mac reports —
    /// while the slider only spans 200…800 pt/s. Above ~67 Hz the hardcoded
    /// gate exceeds the slider's entire range and the control is inert.
    func testSensitivitySliderChangesTheGestureRequired() {
        let gentlest = smallestFiringGesture(rate: 79, sensitivity: 1.0)
        let strictest = smallestFiringGesture(rate: 79, sensitivity: 0.0)

        XCTExpectFailure("Fase 8 (T8.2): minDistance is rate-derived and dominates the slider at any rate above ~67 Hz") {
            XCTAssertLessThan(
                gentlest, strictest,
                "at maximum sensitivity a smaller shake should fire — both are \(gentlest)pt"
            )
        }
    }

    /// PRD §7.3 / Q5 — the same physical gesture must work on any device.
    ///
    /// It doesn't: a 125 Hz mouse needs roughly twice the shake a 60 Hz one
    /// does, because every threshold is per-event rather than per-stroke.
    func testTheSameGestureWorksWhateverTheDeviceRate() {
        let atSixty = smallestFiringGesture(rate: 60, sensitivity: 0.5)
        let atOneTwentyFive = smallestFiringGesture(rate: 125, sensitivity: 0.5)

        XCTExpectFailure("Fase 8 (T8.1, T8.3): thresholds are per-event, so they scale with polling rate") {
            XCTAssertEqual(
                atSixty, atOneTwentyFive, accuracy: 5,
                "same gesture, different device: \(atSixty)pt at 60Hz vs \(atOneTwentyFive)pt at 125Hz"
            )
        }
    }

    /// Not an assertion — the measurement itself, printed so the numbers can
    /// be read straight out of a test run when tuning Fase 8.
    func testPrintTheSensitivityCurve() {
        for rate in [60.0, 79.0, 125.0] {
            print("\n=== device reporting at \(Int(rate)) Hz — distance gate needs \(Int(12 * rate)) pt/s ===")
            for sensitivity in [0.0, 0.25, 0.5, 0.75, 1.0] {
                let minSpeed = CursorShakeDetector.minSpeed(forSensitivity: sensitivity)
                let amplitude = smallestFiringGesture(rate: rate, sensitivity: sensitivity)
                print(String(format: "  slider %.2f -> minSpeed %4.0f pt/s -> smallest shake that fires: %@",
                             sensitivity, minSpeed, amplitude == 0 ? "never" : "\(Int(amplitude)) pt"))
            }
        }
    }
}
