import Combine
import CoreGraphics
import Foundation

/// Live counters for the shake pipeline.
///
/// Summoning by shake passes through twelve stages and every one of them
/// fails the same way — nothing happens (`design.md` §10.1). Bisecting that
/// by guessing is what made a two-line algorithmic bug cost four sessions.
/// This is the instrument that makes the question "why didn't it fire?"
/// answerable without a debugger and without a rebuild.
///
/// Off by default: `record` runs on every mouse-drag event while a drag is in
/// progress, so it must cost nothing when nobody is looking. `isRecording` is
/// a plain stored `Bool` rather than a `UserDefaults` read for exactly that
/// reason.
///
/// Main-thread confined. The event tap's run loop source is added to the main
/// run loop, so `record` is only ever called there, and Settings reads
/// `snapshot` there too.
final class ShakeDiagnostics: ObservableObject {
    static let shared = ShakeDiagnostics()

    /// Everything worth knowing about the recognizer's recent behaviour,
    /// as one value so the view updates atomically.
    struct Snapshot: Equatable {
        var eventsReceived = 0
        var eventsPerSecond: Double = 0

        var belowMinDistance = 0
        var belowMinSpeed = 0
        var continuedStroke = 0
        var reversals = 0
        var idleResets = 0
        var coolingDown = 0
        var fires = 0

        /// The best any single sample managed — what to compare the
        /// thresholds against when everything is being rejected.
        var largestDistance: CGFloat = 0
        var largestSpeed: CGFloat = 0

        var lastOutcome = "—"
        var lastEventAt: Date?

        /// How fast the clock the recognizer measures with runs, compared to
        /// the wall clock. Must be ~1.0. Anything else means `dt` — and so
        /// every speed, the idle reset and the cooldown — is scaled wrong,
        /// which is invisible from any counter on its own.
        var clockRatio: Double = 0

        /// The gate rejecting most samples, if one clearly dominates. This is
        /// the single line worth reading first.
        var dominantRejection: String? {
            let counts = [
                ("distance", belowMinDistance),
                ("speed", belowMinSpeed)
            ]
            guard let (name, count) = counts.max(by: { $0.1 < $1.1 }), count > 0 else { return nil }
            let total = max(eventsReceived, 1)
            let share = Int((Double(count) / Double(total)) * 100)
            guard share >= 25 else { return nil }
            return "\(share)% of samples rejected on \(name)"
        }
    }

    @Published private(set) var snapshot = Snapshot()

    /// Whether to collect at all. Set from Settings; seeded from preferences
    /// so a session started with it on keeps recording.
    var isRecording: Bool {
        didSet {
            guard isRecording != oldValue else { return }
            if persistsPreference {
                AppPreferences.shakeDiagnosticsEnabled = isRecording
            }
            reset()
        }
    }

    /// False for the instances tests build, so exercising the counters can't
    /// write to the real UserDefaults (`PRD.md` Q3).
    private let persistsPreference: Bool

    init(isRecording: Bool = AppPreferences.shakeDiagnosticsEnabled, persistsPreference: Bool = true) {
        self.isRecording = isRecording
        self.persistsPreference = persistsPreference
    }

    /// Accumulated between publishes. Kept apart from `snapshot` so a mouse
    /// moving at 125 Hz doesn't drive 125 SwiftUI updates a second.
    private var live = Snapshot()
    private var lastPublishedAt = Date.distantPast
    private var eventsSincePublish = 0
    private var lastLoggedAt = Date.distantPast

    /// Elapsed time as the recognizer sees it, against elapsed time as the
    /// wall clock sees it. Only gaps short enough to be consecutive samples
    /// of one gesture are accumulated — the idle between two gestures would
    /// otherwise swamp the comparison.
    private var lastEventTimestamp: TimeInterval?
    private var lastEventWallClock: Date?
    private var eventClockElapsed: TimeInterval = 0
    private var wallClockElapsed: TimeInterval = 0
    private static let maxComparableGap: TimeInterval = 0.5

    private static let publishInterval: TimeInterval = 0.2
    private static let logInterval: TimeInterval = 1.0

    /// Publishes the accumulated counters immediately, bypassing the 200 ms
    /// cadence. For tests, which shouldn't have to wait on a wall clock.
    func flush() {
        snapshot = live
    }

    func reset() {
        live = Snapshot()
        eventsSincePublish = 0
        lastEventTimestamp = nil
        lastEventWallClock = nil
        eventClockElapsed = 0
        wallClockElapsed = 0
        snapshot = live
    }

    /// Records one sample's fate. Called from the event tap callback.
    func record(
        outcome: ShakeGestureRecognizer.SampleOutcome,
        measurement: ShakeGestureRecognizer.Measurement?,
        eventTimestamp: TimeInterval? = nil
    ) {
        guard isRecording else { return }

        let now = Date()
        live.eventsReceived += 1
        eventsSincePublish += 1
        live.lastEventAt = now
        live.lastOutcome = Self.describe(outcome)

        if let eventTimestamp {
            recordClockComparison(eventTimestamp: eventTimestamp, now: now)
        }

        if let measurement {
            live.largestDistance = max(live.largestDistance, measurement.distance)
            live.largestSpeed = max(live.largestSpeed, measurement.speed)
        }

        count(outcome)
        publishIfDue()
    }

    /// Split out purely to keep `record` under the complexity limit — the
    /// tally has one arm per outcome and will only grow.
    private func count(_ outcome: ShakeGestureRecognizer.SampleOutcome) {
        switch outcome {
        case .belowMinDistance: live.belowMinDistance += 1
        case .belowMinSpeed: live.belowMinSpeed += 1
        case .continuedStroke: live.continuedStroke += 1
        case .reversal: live.reversals += 1
        case .idleReset: live.idleResets += 1
        case .coolingDown: live.coolingDown += 1
        case .fired: live.fires += 1
        case .firstSample: break
        }
    }

    /// Accumulates the two clocks so their ratio can be reported.
    private func recordClockComparison(eventTimestamp: TimeInterval, now: Date) {
        defer {
            lastEventTimestamp = eventTimestamp
            lastEventWallClock = now
        }
        guard let lastEventTimestamp, let lastEventWallClock else { return }

        let wallGap = now.timeIntervalSince(lastEventWallClock)
        let eventGap = eventTimestamp - lastEventTimestamp
        guard wallGap > 0, wallGap < Self.maxComparableGap, eventGap > 0 else { return }

        wallClockElapsed += wallGap
        eventClockElapsed += eventGap
        live.clockRatio = wallClockElapsed > 0 ? eventClockElapsed / wallClockElapsed : 0
    }

    private func publishIfDue() {
        let now = Date()

        let elapsed = now.timeIntervalSince(lastPublishedAt)
        guard elapsed >= Self.publishInterval else { return }
        live.eventsPerSecond = elapsed > 0 ? Double(eventsSincePublish) / elapsed : 0
        eventsSincePublish = 0
        lastPublishedAt = now
        snapshot = live

        guard now.timeIntervalSince(lastLoggedAt) >= Self.logInterval else { return }
        lastLoggedAt = now
        logSummary()
    }

    /// One line per second into the unified log, so a shake can be diagnosed
    /// from `log show` without the Settings window open.
    private func logSummary() {
        let summary = """
        events=\(live.eventsReceived) rate=\(Int(live.eventsPerSecond))/s \
        rejected(distance)=\(live.belowMinDistance) rejected(speed)=\(live.belowMinSpeed) \
        strokes=\(live.continuedStroke) reversals=\(live.reversals) fires=\(live.fires) \
        maxDistance=\(String(format: "%.1f", live.largestDistance))pt \
        maxSpeed=\(String(format: "%.0f", live.largestSpeed))pt/s \
        clockRatio=\(String(format: "%.3f", live.clockRatio))
        """
        Log.shake.info("📊 \(summary, privacy: .public)")
    }

    static func describe(_ outcome: ShakeGestureRecognizer.SampleOutcome) -> String {
        switch outcome {
        case .firstSample: "first sample"
        case .idleReset: "idle — streak reset"
        case .coolingDown: "cooling down"
        case let .belowMinDistance(distance): String(format: "moved %.1fpt — below minDistance", distance)
        case let .belowMinSpeed(speed): String(format: "%.0fpt/s — below minSpeed", speed)
        case .continuedStroke: "same direction"
        case let .reversal(count): "reversal \(count)"
        case .fired: "🎉 fired"
        }
    }
}
