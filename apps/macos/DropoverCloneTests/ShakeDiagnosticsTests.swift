import CoreGraphics
@testable import DropoverClone
import XCTest

/// The recognizer has to be able to say *which gate* rejected a sample.
/// Twelve stages that all fail as "nothing happens" is what made the failure
/// in design.md §10 cost four sessions.
final class ShakeSampleOutcomeTests: XCTestCase {
    private func makeRecognizer() -> ShakeGestureRecognizer {
        var configuration = ShakeGestureRecognizer.Configuration.default
        configuration.minDistance = 12
        configuration.minSpeed = 400
        return ShakeGestureRecognizer(configuration: configuration)
    }

    func testFirstSampleHasNothingToCompareAgainst() {
        let recognizer = makeRecognizer()

        _ = recognizer.feed(position: .zero, timestamp: 0)

        XCTAssertEqual(recognizer.lastOutcome, .firstSample)
    }

    /// The rejection that matters: this is the gate that silently kills the
    /// gesture on a high-polling-rate mouse, because it measures the gap
    /// between two consecutive *events* rather than the size of the gesture.
    func testASmallStepIsRejectedOnDistanceAndSaysSo() {
        let recognizer = makeRecognizer()
        _ = recognizer.feed(position: .zero, timestamp: 0)

        // 8pt in 8ms — 1000pt/s, comfortably past minSpeed, still under the
        // 12pt gate. Exactly what a 125Hz mouse produces mid-shake.
        _ = recognizer.feed(position: CGPoint(x: 8, y: 0), timestamp: 0.008)

        XCTAssertEqual(recognizer.lastOutcome, .belowMinDistance(8))
        XCTAssertEqual(recognizer.lastMeasurement?.distance, 8)
        XCTAssertEqual(recognizer.lastMeasurement?.speed ?? 0, 1000, accuracy: 1)
    }

    func testASlowButLargeStepIsRejectedOnSpeed() {
        let recognizer = makeRecognizer()
        _ = recognizer.feed(position: .zero, timestamp: 0)

        // 20pt over 200ms — clears the distance gate, 100pt/s is far too slow.
        _ = recognizer.feed(position: CGPoint(x: 20, y: 0), timestamp: 0.2)

        XCTAssertEqual(recognizer.lastOutcome, .belowMinSpeed(100))
    }

    func testAnAcceptedSampleGoingTheSameWayReportsAStroke() {
        let recognizer = makeRecognizer()
        _ = recognizer.feed(position: .zero, timestamp: 0)
        _ = recognizer.feed(position: CGPoint(x: 20, y: 0), timestamp: 0.01)
        XCTAssertEqual(recognizer.lastOutcome, .continuedStroke)

        _ = recognizer.feed(position: CGPoint(x: 40, y: 0), timestamp: 0.02)

        XCTAssertEqual(recognizer.lastOutcome, .continuedStroke)
    }

    func testAReversalIsCountedAndReported() {
        let recognizer = makeRecognizer()
        _ = recognizer.feed(position: .zero, timestamp: 0)
        _ = recognizer.feed(position: CGPoint(x: 20, y: 0), timestamp: 0.01)

        _ = recognizer.feed(position: CGPoint(x: 0, y: 0), timestamp: 0.02)

        XCTAssertEqual(recognizer.lastOutcome, .reversal(count: 1))
    }

    func testFiringIsReported() {
        let recognizer = makeRecognizer()
        var time: TimeInterval = 0
        var x: CGFloat = 0
        for dx: CGFloat in [20, -20, 20, -20, 20] {
            x += dx
            time += 0.01
            _ = recognizer.feed(position: CGPoint(x: x, y: 0), timestamp: time)
        }

        XCTAssertEqual(recognizer.lastOutcome, .fired)
    }

    func testAnIdleGapIsReported() {
        let recognizer = makeRecognizer()
        _ = recognizer.feed(position: .zero, timestamp: 0)

        _ = recognizer.feed(position: CGPoint(x: 1, y: 0), timestamp: 5.0)

        // The idle reset is noted even though the sample then fails a gate.
        XCTAssertNotEqual(recognizer.lastOutcome, .firstSample)
    }
}

/// The counter set behind the Shake Diagnostics window.
final class ShakeDiagnosticsCounterTests: XCTestCase {
    private var diagnostics: ShakeDiagnostics!

    /// Its own instance, never the shared one: `isRecording` persists to
    /// UserDefaults, and a test has no business changing the user's settings
    /// (PRD.md Q3).
    override func setUp() {
        super.setUp()
        diagnostics = ShakeDiagnostics(isRecording: true, persistsPreference: false)
    }

    func testRecordingOffCostsNothing() {
        diagnostics.isRecording = false

        diagnostics.record(outcome: .fired, measurement: nil)
        diagnostics.flush()

        XCTAssertEqual(diagnostics.snapshot.eventsReceived, 0)
    }

    func testCountersAccumulatePerOutcome() {
        diagnostics.record(outcome: .belowMinDistance(8), measurement: .init(distance: 8, speed: 1000))
        diagnostics.record(outcome: .belowMinSpeed(100), measurement: .init(distance: 20, speed: 100))
        diagnostics.record(outcome: .fired, measurement: .init(distance: 30, speed: 3000))
        diagnostics.flush()

        XCTAssertEqual(diagnostics.snapshot.eventsReceived, 3)
        XCTAssertEqual(diagnostics.snapshot.belowMinDistance, 1)
        XCTAssertEqual(diagnostics.snapshot.belowMinSpeed, 1)
        XCTAssertEqual(diagnostics.snapshot.fires, 1)
        XCTAssertEqual(diagnostics.snapshot.largestDistance, 30)
        XCTAssertEqual(diagnostics.snapshot.largestSpeed, 3000)
    }

    func testDominantRejectionNamesTheGateDoingTheDamage() {
        for _ in 0 ..< 20 {
            diagnostics.record(
                outcome: .belowMinDistance(8),
                measurement: .init(distance: 8, speed: 1000)
            )
        }
        diagnostics.flush()

        let dominant = diagnostics.snapshot.dominantRejection

        XCTAssertNotNil(dominant)
        XCTAssertTrue(dominant?.contains("distance") == true, "got: \(dominant ?? "nil")")
    }

    func testNoDominantRejectionWhenSamplesAreGettingThrough() {
        for _ in 0 ..< 20 {
            diagnostics.record(outcome: .continuedStroke, measurement: .init(distance: 30, speed: 3000))
        }
        diagnostics.flush()

        XCTAssertNil(diagnostics.snapshot.dominantRejection, "nothing is being rejected, so nothing should be blamed")
    }

    func testOutcomeDescriptionsAreHumanReadable() {
        XCTAssertTrue(ShakeDiagnostics.describe(.fired).contains("fired"))
        XCTAssertTrue(ShakeDiagnostics.describe(.belowMinDistance(8)).contains("minDistance"))
        XCTAssertTrue(ShakeDiagnostics.describe(.reversal(count: 2)).contains("2"))
    }
}
