import CoreGraphics
import Foundation

/// Captures the raw event stream to a file, so a gesture a person actually
/// performed can be replayed in a test.
///
/// Off unless explicitly started, and bounded: a 71 Hz stream is ~4300
/// samples a minute, and a recording nobody stopped must not grow without
/// limit.
final class ShakeTraceRecorder: ObservableObject {
    static let shared = ShakeTraceRecorder()

    @Published private(set) var isRecording = false
    @Published private(set) var sampleCount = 0
    /// Where the last completed recording was written.
    @Published private(set) var lastWrittenURL: URL?

    private var samples: [ShakeTrace.Sample] = []
    private var startTimestamp: TimeInterval?
    private var label = "trace"

    /// ~90 seconds at 100 Hz. Well past any gesture worth recording.
    private static let maxSamples = 9000

    var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DropoverClone/Traces", isDirectory: true)
    }

    func start(label: String) {
        self.label = label.isEmpty ? "trace" : label
        samples.removeAll(keepingCapacity: true)
        startTimestamp = nil
        sampleCount = 0
        isRecording = true
        Log.shake.info("Trace recording started: \(self.label, privacy: .public)")
    }

    /// Stops and writes the trace. Returns where it landed, or nil if nothing
    /// was captured.
    @discardableResult
    func stop() -> URL? {
        isRecording = false
        guard !samples.isEmpty else {
            Log.shake.warning("Trace recording stopped with no samples — was a mouse button held?")
            return nil
        }

        let trace = ShakeTrace(label: label, recordedAt: Date(), samples: samples)
        let url = write(trace)
        lastWrittenURL = url
        samples.removeAll()
        return url
    }

    /// Called from the event tap alongside the diagnostics counters.
    func record(position: CGPoint, timestamp: TimeInterval) {
        guard isRecording, samples.count < Self.maxSamples else { return }

        // Normalised to the first sample so a trace doesn't carry this Mac's
        // uptime around with it.
        let start = startTimestamp ?? timestamp
        if startTimestamp == nil {
            startTimestamp = timestamp
        }

        samples.append(ShakeTrace.Sample(x: position.x, y: position.y, t: timestamp - start))
        sampleCount = samples.count
    }

    private func write(_ trace: ShakeTrace) -> URL? {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601

            let safeName = ShelfStagingService.sanitizedFilename(trace.label)
            let stamp = Int(Date().timeIntervalSince1970)
            let url = directory.appendingPathComponent("\(safeName)-\(stamp).json")
            try encoder.encode(trace).write(to: url, options: .atomic)

            Log.shake.info("Trace written: \(url.lastPathComponent, privacy: .public) — \(trace.samples.count, privacy: .public) samples at \(Int(trace.eventRate), privacy: .public)/s")
            return url
        } catch {
            Log.shake.error("Failed to write trace: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
