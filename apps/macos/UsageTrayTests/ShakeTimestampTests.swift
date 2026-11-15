import Darwin
@testable import UsageTray
import XCTest

/// Locks down the `CGEvent.timestamp` → seconds conversion the shake
/// detector feeds into `ShakeGestureRecognizer`.
///
/// The previous version of this file is the cautionary tale. It built its
/// input with `machTime(fromSeconds:)` — the exact inverse of the function
/// under test — so every case round-tripped through the assumption that was
/// wrong, and passed with total confidence while the conversion was off by
/// 41.67x. A test cannot check a unit it also invents.
///
/// What follows asserts the unit *directly*, against constants no helper
/// derived. The live guard is `ShakeDiagnostics.clockRatio`, which compares
/// this conversion against the wall clock — a reference we don't control,
/// which is exactly why it caught what these tests could not.
@MainActor
final class ShakeTimestampTests: XCTestCase {
    func testTheRawValueIsNanoseconds() {
        // Stated as a fact about the unit, not as a round trip.
        XCTAssertEqual(CursorShakeDetector.seconds(fromEventTimestamp: 1_000_000_000), 1.0, accuracy: 1e-9)
        XCTAssertEqual(CursorShakeDetector.seconds(fromEventTimestamp: 500_000_000), 0.5, accuracy: 1e-9)
        XCTAssertEqual(CursorShakeDetector.seconds(fromEventTimestamp: 10_000_000), 0.01, accuracy: 1e-9)
    }

    /// The regression that cost four sessions: applying the mach timebase to
    /// a value already in nanoseconds. On Apple Silicon that is a 41.67x
    /// inflation of every interval.
    func testTheMachTimebaseIsNotApplied() throws {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        guard timebase.numer != timebase.denom else {
            throw XCTSkip("1:1 timebase — the two conversions coincide, so there is nothing to tell apart here.")
        }

        let oneSecond = CursorShakeDetector.seconds(fromEventTimestamp: 1_000_000_000)
        let ifTimebaseWereApplied = 1.0 * Double(timebase.numer) / Double(timebase.denom)

        XCTAssertEqual(oneSecond, 1.0, accuracy: 1e-9)
        XCTAssertNotEqual(oneSecond, ifTimebaseWereApplied, accuracy: 0.001)
    }

    func testIntervalsSurviveTheConversion() {
        // 12.7ms apart — the real spacing measured at the ~79/s event rate
        // this Mac produces during a drag.
        let first = CursorShakeDetector.seconds(fromEventTimestamp: 1_000_000_000)
        let second = CursorShakeDetector.seconds(fromEventTimestamp: 1_012_700_000)

        XCTAssertEqual(second - first, 0.0127, accuracy: 1e-9)
    }

    /// With the conversion correct, a sample moving 12pt in one 12.7ms frame
    /// is ~945pt/s — a real, ordinary shake. Under the inflated conversion
    /// the same motion read as 23pt/s and could never clear any threshold.
    func testARealFrameProducesARealisticSpeed() {
        let dt = CursorShakeDetector.seconds(fromEventTimestamp: 1_012_700_000)
            - CursorShakeDetector.seconds(fromEventTimestamp: 1_000_000_000)
        let speed = 12.0 / dt

        XCTAssertEqual(speed, 945, accuracy: 5)
    }
}
