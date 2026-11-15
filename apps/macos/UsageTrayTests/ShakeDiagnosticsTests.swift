import CoreGraphics
@testable import UsageTray
import XCTest

/// The recognizer has to be able to say *which* stage rejected a sample.
/// Twelve stages that all fail as "nothing happens" is what made the failure
/// in design.md §10 cost four sessions.
@MainActor
final class ShakeSampleOutcomeTests: XCTestCase {
    private func makeRecognizer() -> ShakeGestureRecognizer {
        ShakeGestureRecognizer()
    }

    func testFirstSampleHasNothingToCompareAgainst() {
        let recognizer = makeRecognizer()

        _ = recognizer.feed(position: .zero, timestamp: 0)

        XCTAssertEqual(recognizer.lastOutcome, .firstSample)
    }

    /// Movement below `directionQuantum` is gathered, not discarded. This is
    /// what makes the recognizer independent of polling rate: at 1000 Hz it
    /// takes many samples to travel 6 pt, at 60 Hz it takes one, and either
    /// way a direction is taken every 6 pt.
    func testSmallMovementIsGatheredRatherThanRejected() {
        let recognizer = makeRecognizer()
        _ = recognizer.feed(position: .zero, timestamp: 0)

        _ = recognizer.feed(position: CGPoint(x: 2, y: 0), timestamp: 0.001)
        XCTAssertEqual(recognizer.lastOutcome, .accumulating(2))

        _ = recognizer.feed(position: CGPoint(x: 4, y: 0), timestamp: 0.002)
        XCTAssertEqual(recognizer.lastOutcome, .accumulating(4))

        // Crossing the quantum finally yields a direction.
        _ = recognizer.feed(position: CGPoint(x: 7, y: 0), timestamp: 0.003)
        XCTAssertEqual(recognizer.lastOutcome, .continuedStroke)
    }

    func testTravellingTheSameWayExtendsOneStroke() {
        let recognizer = makeRecognizer()
        _ = recognizer.feed(position: .zero, timestamp: 0)
        for step in 1 ... 5 {
            _ = recognizer.feed(position: CGPoint(x: CGFloat(step) * 20, y: 0), timestamp: Double(step) * 0.01)
        }

        XCTAssertEqual(recognizer.lastOutcome, .continuedStroke)
    }

    /// A twitch that reverses after a few points is jitter, and must not
    /// count toward a gesture.
    func testAReversalEndingATinyStrokeIsJitter() {
        let recognizer = makeRecognizer()
        _ = recognizer.feed(position: .zero, timestamp: 0)
        _ = recognizer.feed(position: CGPoint(x: 10, y: 0), timestamp: 0.01)
        _ = recognizer.feed(position: CGPoint(x: 0, y: 0), timestamp: 0.02)

        guard case let .strokeTooShort(length) = recognizer.lastOutcome else {
            return XCTFail("expected a too-short stroke, got \(recognizer.lastOutcome)")
        }
        XCTAssertLessThan(length, ShakeGestureRecognizer.Configuration.default.minStrokeLength)
    }

    /// The rule that stops a window drag becoming a shelf: an arm long enough
    /// to be travel rather than oscillation doesn't count, and resets the
    /// gesture so crossing the screen twice never accumulates.
    func testAReversalEndingALongTravelDoesNotCount() {
        let recognizer = makeRecognizer()
        _ = recognizer.feed(position: .zero, timestamp: 0)
        _ = recognizer.feed(position: CGPoint(x: 900, y: 0), timestamp: 0.3)
        _ = recognizer.feed(position: CGPoint(x: 0, y: 0), timestamp: 0.6)

        guard case let .strokeTooLong(length) = recognizer.lastOutcome else {
            return XCTFail("expected a too-long stroke, got \(recognizer.lastOutcome)")
        }
        XCTAssertGreaterThan(length, ShakeGestureRecognizer.Configuration.default.maxStrokeLength)
    }

    func testAReversalEndingAPlausibleStrokeCounts() {
        let recognizer = makeRecognizer()
        _ = recognizer.feed(position: .zero, timestamp: 0)
        _ = recognizer.feed(position: CGPoint(x: 120, y: 0), timestamp: 0.05)
        _ = recognizer.feed(position: CGPoint(x: 0, y: 0), timestamp: 0.10)

        XCTAssertEqual(recognizer.lastOutcome, .reversal(count: 1))
    }

    /// The bound the old recognizer lacked entirely: reversals spread out in
    /// time are a drag, not a shake. Half a second apart means no more than
    /// two ever coexist in the 0.6s window, however long the drag goes on.
    func testReversalsOutsideTheWindowNeverAccumulate() {
        var configuration = ShakeGestureRecognizer.Configuration.default
        configuration.requiredReversals = 3
        configuration.idleResetInterval = 10 // isolate the window from the idle rule
        let recognizer = ShakeGestureRecognizer(configuration: configuration)

        var fired = false
        var x: CGFloat = 0
        var time = 0.0
        for _ in 0 ..< 12 {
            x = x == 0 ? 120 : 0
            time += 0.5
            fired = recognizer.feed(position: CGPoint(x: x, y: 0), timestamp: time) || fired
        }

        XCTAssertFalse(fired, "twelve reversals half a second apart is a wandering drag, not a shake")
    }
}

/// The counter set behind the Shake Diagnostics window.
@MainActor
final class ShakeDiagnosticsCounterTests: XCTestCase {
    private var diagnostics: ShakeDiagnostics!

    /// Its own instance, never the shared one: `isRecording` persists to
    /// UserDefaults, and a test has no business changing the user's settings
    /// (docs/dropsini-prd.md Q3).
    override func setUp() {
        super.setUp()
        diagnostics = ShakeDiagnostics(isRecording: true, persistsPreference: false)
    }

    func testRecordingOffCostsNothing() {
        diagnostics.isRecording = false

        diagnostics.record(outcome: .fired)
        diagnostics.flush()

        XCTAssertEqual(diagnostics.snapshot.eventsReceived, 0)
    }

    func testCountersAccumulatePerOutcome() {
        diagnostics.record(outcome: .accumulating(3))
        diagnostics.record(outcome: .strokeTooShort(10), strokeLength: 10)
        diagnostics.record(outcome: .strokeTooLong(900), strokeLength: 900)
        diagnostics.record(outcome: .fired, strokeLength: 150)
        diagnostics.flush()

        XCTAssertEqual(diagnostics.snapshot.eventsReceived, 4)
        XCTAssertEqual(diagnostics.snapshot.accumulating, 1)
        XCTAssertEqual(diagnostics.snapshot.strokeTooShort, 1)
        XCTAssertEqual(diagnostics.snapshot.strokeTooLong, 1)
        XCTAssertEqual(diagnostics.snapshot.fires, 1)
        XCTAssertEqual(diagnostics.snapshot.longestStroke, 900)
    }

    func testDominantRejectionNamesTheStageDoingTheDamage() {
        for _ in 0 ..< 20 {
            diagnostics.record(outcome: .strokeTooLong(1500), strokeLength: 1500)
        }
        diagnostics.flush()

        let dominant = diagnostics.snapshot.dominantRejection

        XCTAssertNotNil(dominant)
        XCTAssertTrue(dominant?.contains("too long") == true, "got: \(dominant ?? "nil")")
    }

    func testNoDominantRejectionWhenSamplesAreGettingThrough() {
        for _ in 0 ..< 20 {
            diagnostics.record(outcome: .continuedStroke)
        }
        diagnostics.flush()

        XCTAssertNil(diagnostics.snapshot.dominantRejection, "nothing is being rejected, so nothing should be blamed")
    }

    func testOutcomeDescriptionsAreHumanReadable() {
        XCTAssertTrue(ShakeDiagnostics.describe(.fired).contains("fired"))
        XCTAssertTrue(ShakeDiagnostics.describe(.strokeTooLong(900)).contains("travelling"))
        XCTAssertTrue(ShakeDiagnostics.describe(.reversal(count: 2)).contains("2"))
    }
}
