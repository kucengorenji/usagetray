@testable import UsageTray
import XCTest

/// The sensitivity slider, which now controls how many direction reversals
/// inside the recognizer's window make a shake.
///
/// It used to map onto a *speed* threshold, and the recorded corpus showed
/// that did nothing: `minDistance` demanded 12 × the polling rate in pt/s —
/// 948 pt/s on this Mac — while the slider only spanned 200…800 pt/s, so the
/// hardcoded gate dominated at every position (`design.md` §10.2). The
/// numbers below come from the corpus: a brisk shake produces 7 reversals in
/// 0.6s, a gentle one 3, and every recorded drag tops out at 2.
@MainActor
final class ShakeSensitivityTests: XCTestCase {
    func testMaximumSensitivityAcceptsTheGentlestRealShake() {
        XCTAssertEqual(CursorShakeDetector.requiredReversals(forSensitivity: 1.0), 3)
    }

    func testMinimumSensitivityDemandsADeliberateShake() {
        XCTAssertEqual(CursorShakeDetector.requiredReversals(forSensitivity: 0.0), 5)
    }

    func testTheMiddleSitsBetweenThem() {
        XCTAssertEqual(CursorShakeDetector.requiredReversals(forSensitivity: 0.5), 4)
    }

    func testHigherSensitivityNeverDemandsMore() {
        let steps = stride(from: 0.0, through: 1.0, by: 0.05)
            .map { CursorShakeDetector.requiredReversals(forSensitivity: $0) }

        XCTAssertEqual(steps, steps.sorted(by: >), "raising sensitivity must never make the gesture harder")
    }

    func testOutOfRangeValuesAreClamped() {
        XCTAssertEqual(CursorShakeDetector.requiredReversals(forSensitivity: -5), 5)
        XCTAssertEqual(CursorShakeDetector.requiredReversals(forSensitivity: 42), 3)
    }

    /// Every setting must still reject ordinary work — a sensitivity control
    /// that trades false negatives for false positives is not a control.
    func testEvenTheMostSensitiveSettingIsAboveEveryRecordedDrag() {
        // The busiest 0.6s of any recorded drag contains 2 counted reversals.
        XCTAssertGreaterThan(CursorShakeDetector.requiredReversals(forSensitivity: 1.0), 2)
    }
}
