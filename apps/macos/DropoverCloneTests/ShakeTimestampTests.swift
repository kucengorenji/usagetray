import Darwin
@testable import DropoverClone
import XCTest

/// Locks down the `CGEvent.timestamp` → seconds conversion the shake
/// detector feeds into `ShakeGestureRecognizer`.
///
/// This used to be a plain `/ 1_000_000_000.0`, which is only correct on a
/// machine whose mach timebase is 1:1 (Intel). On Apple Silicon it's 125/3,
/// so every `dt` came out ~41.67x too small — which silently disabled the
/// speed filter, the idle reset, and the cooldown all at once. These tests
/// drive the recognizer with *mach-unit* timestamps (what the event tap
/// actually hands over) rather than pre-converted seconds, so the
/// conversion itself is part of what's under test.
final class ShakeTimestampTests: XCTestCase {
    private var timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// The inverse of what the detector does: seconds → raw mach units, so a
    /// test can express intent in seconds and still exercise the conversion.
    private func machTime(fromSeconds seconds: TimeInterval) -> UInt64 {
        UInt64((seconds * 1_000_000_000.0 * TimeInterval(timebase.denom) / TimeInterval(timebase.numer)).rounded())
    }

    func testConversionRoundTripsThroughTheMachTimebase() {
        for seconds in [0.001, 0.01, 0.5, 1.0, 60.0] {
            let converted = CursorShakeDetector.seconds(fromMachTime: machTime(fromSeconds: seconds))
            XCTAssertEqual(converted, seconds, accuracy: 0.000_001, "\(seconds)s should survive the round trip")
        }
    }

    func testConversionAppliesTheTimebaseRatio() {
        // The bug in one line: on any machine where numer != denom, dividing
        // the raw value by 1e9 is not the same as converting it.
        let raw = machTime(fromSeconds: 1.0)
        let naive = TimeInterval(raw) / 1_000_000_000.0
        let correct = CursorShakeDetector.seconds(fromMachTime: raw)

        XCTAssertEqual(correct, 1.0, accuracy: 0.000_001)
        if timebase.numer != timebase.denom {
            XCTAssertNotEqual(naive, correct, accuracy: 0.001, "the naive conversion must not be mistaken for the real one")
        }
    }

    func testSlowDeliberateDragWithRealTimestampsDoesNotTrigger() {
        // 20pt every 500ms = 40pt/s, far below the 200...800pt/s threshold
        // range. Under the old conversion this read as ~1667pt/s on Apple
        // Silicon and fired — the exact false-positive users were hitting.
        let recognizer = ShakeGestureRecognizer()
        var fired = false
        var x: CGFloat = 0
        var seconds: TimeInterval = 0

        for dx: CGFloat in [20, -20, 20, -20, 20, -20] {
            x += dx
            seconds += 0.5
            let timestamp = CursorShakeDetector.seconds(fromMachTime: machTime(fromSeconds: seconds))
            fired = recognizer.feed(position: CGPoint(x: x, y: 0), timestamp: timestamp) || fired
        }

        XCTAssertFalse(fired, "a slow back-and-forth drag must not register as a shake")
    }

    func testFastShakeWithRealTimestampsTriggers() {
        // 20pt every 10ms = 2000pt/s — a real shake, and it still has to work
        // once the conversion is correct.
        let recognizer = ShakeGestureRecognizer()
        var fired = false
        var x: CGFloat = 0
        var seconds: TimeInterval = 0

        for dx: CGFloat in [20, -20, 20, -20, 20] {
            x += dx
            seconds += 0.01
            let timestamp = CursorShakeDetector.seconds(fromMachTime: machTime(fromSeconds: seconds))
            fired = recognizer.feed(position: CGPoint(x: x, y: 0), timestamp: timestamp) || fired
        }

        XCTAssertTrue(fired, "a fast back-and-forth shake should still trigger")
    }

    func testCooldownSpansRealSecondsNotMachUnits() {
        let recognizer = ShakeGestureRecognizer()
        var fireCount = 0
        var x: CGFloat = 0
        var seconds: TimeInterval = 0

        // Two full shakes 0.5s apart — well inside the 1.5s cooldown, so only
        // the first may fire. Under the old conversion the cooldown lasted
        // ~36ms of real time and the second burst fired too.
        for burst in 0 ..< 2 {
            if burst == 1 { seconds += 0.5 }
            for dx: CGFloat in [20, -20, 20, -20, 20] {
                x += dx
                seconds += 0.01
                let timestamp = CursorShakeDetector.seconds(fromMachTime: machTime(fromSeconds: seconds))
                if recognizer.feed(position: CGPoint(x: x, y: 0), timestamp: timestamp) {
                    fireCount += 1
                }
            }
        }

        XCTAssertEqual(fireCount, 1, "the second shake falls inside the cooldown and must be swallowed")
    }
}
