import CoreGraphics
@testable import UsageTray
import XCTest

/// The replay and resampling machinery the recorded corpus depends on.
///
/// These test the harness, not the gesture — a resampler that quietly
/// distorts the path would produce exactly the kind of confident, wrong
/// evidence that design.md §10.3 and §10.5 are both about.
@MainActor
final class ShakeTraceTests: XCTestCase {
    /// A smooth oscillation, as a stand-in until the real corpus lands.
    private func syntheticTrace(rate: Double, amplitude: CGFloat, cycles: Double = 4) -> ShakeTrace {
        let period = 0.18
        var samples: [ShakeTrace.Sample] = []
        var t = 0.0
        while t < period * cycles {
            samples.append(ShakeTrace.Sample(
                x: Double(sin(2 * Double.pi * t / period) * amplitude / 2),
                y: 0,
                t: t
            ))
            t += 1.0 / rate
        }
        return ShakeTrace(label: "synthetic", recordedAt: Date(), samples: samples)
    }

    func testEventRateIsReportedFromTheSamples() {
        let trace = syntheticTrace(rate: 80, amplitude: 100)

        XCTAssertEqual(trace.eventRate, 80, accuracy: 2)
    }

    func testResamplingKeepsTheCursorPath() {
        let original = syntheticTrace(rate: 200, amplitude: 100)
        let resampled = original.resampled(to: 50)

        XCTAssertEqual(resampled.eventRate, 50, accuracy: 2)
        XCTAssertEqual(resampled.duration, original.duration, accuracy: 0.05)

        // The path itself must be untouched: same extent, same excursion.
        let originalPeak = original.samples.map { abs($0.x) }.max() ?? 0
        let resampledPeak = resampled.samples.map { abs($0.x) }.max() ?? 0
        XCTAssertEqual(resampledPeak, originalPeak, accuracy: originalPeak * 0.1)
    }

    func testResamplingUpwardsInterpolatesRatherThanInventingMotion() {
        let original = syntheticTrace(rate: 60, amplitude: 100)
        let resampled = original.resampled(to: 240)

        XCTAssertGreaterThan(resampled.samples.count, original.samples.count * 3)
        let originalPeak = original.samples.map { abs($0.x) }.max() ?? 0
        let resampledPeak = resampled.samples.map { abs($0.x) }.max() ?? 0
        XCTAssertLessThanOrEqual(resampledPeak, originalPeak + 1, "interpolation must not overshoot the recorded path")
    }

    func testReplayCountsFires() {
        let trace = syntheticTrace(rate: 80, amplitude: 400)
        let recognizer = ShakeGestureRecognizer()

        let fires = trace.replay(into: recognizer)

        XCTAssertGreaterThan(fires, 0, "a 400pt shake should fire at least once")
    }

    func testATraceSurvivesARoundTripThroughJSON() throws {
        let trace = syntheticTrace(rate: 80, amplitude: 100)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(ShakeTrace.self, from: encoder.encode(trace))

        XCTAssertEqual(decoded.samples.count, trace.samples.count)
        XCTAssertEqual(decoded.label, trace.label)
        XCTAssertEqual(decoded.samples.first?.x ?? 0, trace.samples.first?.x ?? 0, accuracy: 1e-9)
    }

    /// The whole point of the resampler, stated as the thing it will be used
    /// to prove — and currently failing, exactly as PRD §7.3 says.
    func testOneGestureReplayedAtThreeRatesGivesOneVerdict() {
        let recorded = syntheticTrace(rate: 240, amplitude: 120)

        let verdicts = [60.0, 125.0, 1000.0].map { rate -> Bool in
            recorded.resampled(to: rate).replay(into: ShakeGestureRecognizer()) > 0
        }

        XCTAssertTrue(
            verdicts.allSatisfy { $0 == verdicts[0] },
            "same recorded gesture, different rates: 60Hz=\(verdicts[0]) 125Hz=\(verdicts[1]) 1000Hz=\(verdicts[2])"
        )
    }
}

/// Every service that owns a location must be usable without touching the
/// user's real files (`docs/dropsini-prd.md` Q3). This is the audit, as a test — the
/// selection tests once cleared a real shelf, staged files and all.
@MainActor
final class TestIsolationTests: XCTestCase {
    func testStagingCanBePointedAtAScratchDirectory() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("IsolationTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let staging = ShelfStagingService(root: scratch)
        XCTAssertEqual(staging.root, scratch)

        let source = scratch.appendingPathComponent("source.txt")
        try Data("hello".utf8).write(to: source)
        let staged = staging.stageFileSync(sourceURL: source, itemID: UUID())

        XCTAssertNotNil(staged)
        XCTAssertTrue(staged?.path.hasPrefix(scratch.path) == true, "staged outside the scratch directory")
    }

    func testShelfManagerCanBeBuiltWithoutPersistence() {
        let manager = ShelfManager(persistence: nil)
        let shelf = manager.createDefaultShelf()

        shelf.store.add(ShelfItem(text: "not written to disk"))

        XCTAssertEqual(shelf.store.items.count, 1)
    }

    func testDiagnosticsCanBeBuiltWithoutWritingPreferences() {
        let diagnostics = ShakeDiagnostics(isRecording: true, persistsPreference: false)

        diagnostics.isRecording = false

        XCTAssertFalse(diagnostics.isRecording)
    }
}
