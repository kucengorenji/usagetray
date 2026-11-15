import CoreGraphics
@testable import UsageTray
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
@MainActor
final class ShakeTraceCorpusTests: XCTestCase {
    private func trace(_ name: String) throws -> ShakeTrace {
        let bundle = Bundle(for: type(of: self))
        let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "json"), "missing trace: \(name).json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ShakeTrace.self, from: Data(contentsOf: url))
    }

    /// Ordinary work, recorded. None of it may ever summon a shelf.
    private let negativeTraces = [
        "slow-drag",
        "window-drag", "window-drag-2", "window-drag-3", "window-drag-4",
        "finder-to-finder", "finder-to-finder-2", "finder-to-finder-3", "finder-to-finder-4"
    ]

    private func recognizer(sensitivity: Double = 1.0) -> ShakeGestureRecognizer {
        var configuration = ShakeGestureRecognizer.Configuration.default
        configuration.requiredReversals = CursorShakeDetector.requiredReversals(forSensitivity: sensitivity)
        return ShakeGestureRecognizer(configuration: configuration)
    }

    private func fires(_ name: String, sensitivity: Double = 1.0) throws -> Int {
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

    /// Recorded as a diagonal shake — and the recording says it isn't one.
    ///
    /// 5 direction changes across 4.4s, roughly one every 0.7s, against the
    /// brisk shake's 13 in 1.8s; its median stroke is 1509pt, longer than
    /// most of the window drags. By every measure that separates a shake from
    /// a drag, this is a drag.
    ///
    /// It fired under the old recognizer, for exactly the reason a window
    /// drag did. It correctly does not now. Asserted as it actually behaves
    /// rather than as it was labelled, and left in the corpus unmodified: a
    /// corpus stops being evidence the moment it is edited to agree with us.
    /// A genuinely rapid diagonal shake still needs recording — that is
    /// T8.6, and until it exists nothing here proves diagonal shakes work.
    func testTheDiagonalRecordingIsNotARapidShakeAndDoesNotFire() throws {
        XCTAssertEqual(try fires("diagonal-shake"), 0)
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
        for name in ["window-drag", "window-drag-2", "window-drag-3", "window-drag-4"] {
            XCTAssertEqual(try fires(name), 0, "\(name) summoned a shelf")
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

        XCTAssertTrue(
            verdicts.allSatisfy { $0 },
            "one gesture, three devices: 60Hz=\(verdicts[0]) 125Hz=\(verdicts[1]) 1000Hz=\(verdicts[2])"
        )
    }

    func testNegativesStayNegativeAtEveryDeviceRate() throws {
        // Whatever Fase 8 does to make the positives work must not turn
        // dragging a window into a shelf on a faster mouse.
        var falsePositives: [String] = []
        for name in negativeTraces {
            let recorded = try trace(name)
            for rate in [60.0, 125.0, 1000.0] where recorded.resampled(to: rate).replay(into: recognizer()) > 0 {
                falsePositives.append("\(name)@\(Int(rate))Hz")
            }
        }

        XCTAssertEqual(falsePositives, [], "false positives: \(falsePositives.joined(separator: ", "))")
    }

    // MARK: - The sensitivity slider (PRD §7.4)

    /// The criterion the old slider could not meet: moving it must
    /// measurably change what fires.
    ///
    /// It now does, and the corpus is what makes that checkable. A brisk
    /// shake packs 7 reversals into its busiest 0.6s and a gentle one 3, so
    /// demanding 5 admits only the deliberate gesture while demanding 3
    /// admits both.
    func testTheSliderChangesWhichShakesCount() throws {
        XCTAssertGreaterThan(try fires("brisk-shake", sensitivity: 0.0), 0, "a deliberate shake must work at every setting")
        XCTAssertEqual(try fires("gentle-shake", sensitivity: 0.0), 0, "at minimum sensitivity a gentle shake should not be enough")
        XCTAssertGreaterThan(try fires("gentle-shake", sensitivity: 1.0), 0, "at maximum sensitivity it should be")
    }

    /// A sensitivity control that trades false negatives for false positives
    /// is not a control. Ordinary work must stay silent at every setting.
    func testNoSettingTurnsOrdinaryWorkIntoAShake() throws {
        for name in negativeTraces {
            for sensitivity in [0.0, 0.5, 1.0] {
                XCTAssertEqual(
                    try fires(name, sensitivity: sensitivity), 0,
                    "\(name) fired at sensitivity \(sensitivity)"
                )
            }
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
