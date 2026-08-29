import CoreGraphics
@testable import DropoverClone
import XCTest

/// The recorded corpus: real gestures, performed by a person on this Mac,
/// replayed through the recognizer.
///
/// This is the answer to `design.md` §10.3 and §10.5. Both times a green
/// suite certified a dead feature, the tests had built their input from the
/// same assumption the code was wrong about. These cases cannot do that —
/// nobody chose their numbers.
///
/// Recorded rates vary from 42/s to 75/s across the corpus, which is itself
/// worth knowing: the event rate is not a constant of the machine, so any
/// threshold that is secretly a function of it is unstable in ordinary use.
final class ShakeTraceCorpusTests: XCTestCase {
    private func trace(_ name: String) throws -> ShakeTrace {
        let bundle = Bundle(for: type(of: self))
        let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "json"), "missing trace: \(name).json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ShakeTrace.self, from: Data(contentsOf: url))
    }

    private func recognizer(sensitivity: Double = 0.5) -> ShakeGestureRecognizer {
        var configuration = ShakeGestureRecognizer.Configuration.default
        configuration.minSpeed = CursorShakeDetector.minSpeed(forSensitivity: sensitivity)
        return ShakeGestureRecognizer(configuration: configuration)
    }

    private func fires(_ name: String, sensitivity: Double = 0.5) throws -> Int {
        try trace(name).replay(into: recognizer(sensitivity: sensitivity))
    }

    // MARK: - Gestures that must summon a shelf

    func testABriskShakeFires() throws {
        XCTAssertGreaterThan(try fires("brisk-shake"), 0)
    }

    func testAGentleShakeFires() throws {
        // Half effort, median step 8.9pt — under the 12pt gate. It fires
        // anyway, because the peaks of each stroke clear it even when the
        // median doesn't. Worth keeping: it's the smallest gesture in the
        // corpus that must survive Fase 8.
        XCTAssertGreaterThan(try fires("gentle-shake"), 0)
    }

    /// Recorded as a diagonal shake, but the recording says otherwise: 5
    /// direction changes across 4.4s — roughly one every 0.7s — against the
    /// brisk shake's 13 in 1.8s. By any reversal-density measure it is
    /// indistinguishable from the window drag below, which must NOT fire.
    ///
    /// It fires today only because the recognizer has no bound on the time
    /// its three reversals may span, which is the same defect that makes
    /// window-drag a false positive. Left recorded rather than quietly
    /// reclassified: the corpus is evidence, and this trace needs
    /// re-recording as an actual rapid diagonal shake before it can assert
    /// anything.
    func testADiagonalShakeFires() throws {
        XCTAssertGreaterThan(try fires("diagonal-shake"), 0, "passes for the wrong reason — see the doc comment")
    }

    // MARK: - Ordinary work that must NOT summon a shelf

    // These matter as much as the ones above: a recognizer that fires on
    // everything is not an improvement on one that fires on nothing.

    func testASlowDragDoesNotFire() throws {
        XCTAssertEqual(try fires("slow-drag"), 0)
    }

    /// The false positive that matters: dragging a window around summons a
    /// shelf.
    ///
    /// It is also the trace that shows *why*. A window drag produces a median
    /// step of 27pt — more than twice the brisk shake's 12.9pt — so no
    /// threshold on distance or speed can separate the two. What separates
    /// them is how tightly the direction changes are packed: 2 reversals in
    /// the busiest 0.6s here, against 7 for a brisk shake. The recognizer
    /// counts three reversals with no bound on how long they may take to
    /// arrive, so any drag that wanders eventually reaches three.
    func testDraggingAWindowDoesNotFire() throws {
        let fireCount = try fires("window-drag")
        XCTExpectFailure("Fase 8 (T8.1): reversals need a bounded time window — three of them over two seconds is not a shake") {
            XCTAssertEqual(fireCount, 0)
        }
    }

    func testAnOrdinaryFileDragDoesNotFire() throws {
        XCTAssertEqual(try fires("finder-to-finder"), 0)
    }

    // MARK: - Rate invariance (PRD §7.3)

    func testTheSameRecordedShakeFiresAtEveryDeviceRate() throws {
        let recorded = try trace("brisk-shake")
        let verdicts = [60.0, 125.0, 1000.0].map { rate in
            recorded.resampled(to: rate).replay(into: recognizer()) > 0
        }

        XCTExpectFailure("Fase 8 (T8.1, T8.3): per-event thresholds tie the verdict to the polling rate") {
            XCTAssertTrue(
                verdicts.allSatisfy { $0 },
                "one gesture, three devices: 60Hz=\(verdicts[0]) 125Hz=\(verdicts[1]) 1000Hz=\(verdicts[2])"
            )
        }
    }

    func testNegativesStayNegativeAtEveryDeviceRate() throws {
        // Whatever Fase 8 does to make the positives work must not turn
        // dragging a window into a shelf on a faster mouse.
        var falsePositives: [String] = []
        for name in ["window-drag", "slow-drag", "finder-to-finder"] {
            let recorded = try trace(name)
            for rate in [60.0, 125.0, 1000.0] where recorded.resampled(to: rate).replay(into: recognizer()) > 0 {
                falsePositives.append("\(name)@\(Int(rate))Hz")
            }
        }

        // Resampling makes it worse, which is the rate-dependence showing its
        // other face: an ordinary file drag becomes a shake on a slower mouse.
        XCTExpectFailure("Fase 8 (T8.1, T8.3): ordinary drags fire once resampled") {
            XCTAssertEqual(falsePositives, [], "false positives: \(falsePositives.joined(separator: ", "))")
        }
    }

    // MARK: - What the corpus says about the input itself

    func testTheCorpusSpansARangeOfEventRates() throws {
        let rates = try ["brisk-shake", "gentle-shake", "slow-drag", "window-drag", "finder-to-finder", "diagonal-shake"]
            .map { try trace($0).eventRate }

        let spread = (rates.max() ?? 0) - (rates.min() ?? 0)
        XCTAssertGreaterThan(spread, 20, "the recorded rates vary by \(Int(spread))/s — thresholds must not depend on it")
    }
}
