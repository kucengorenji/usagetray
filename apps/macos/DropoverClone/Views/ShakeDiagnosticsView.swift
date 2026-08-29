import AppKit
import SwiftUI

/// The shake pipeline, made visible.
///
/// The point is the first section: every stage between "the app launched"
/// and "a shelf appeared", each reporting its own state. Twelve stages that
/// all fail as "nothing happens" is what made `design.md` §10 expensive, and
/// this is the answer to it — the question "why didn't it fire?" should take
/// one glance, not one session.
struct ShakeDiagnosticsView: View {
    @ObservedObject private var diagnostics = ShakeDiagnostics.shared
    @ObservedObject private var recorder = ShakeTraceRecorder.shared
    @State private var isRecording = ShakeDiagnostics.shared.isRecording
    @State private var traceLabel = ""

    /// Stage states are read, not observed — none of them post a change
    /// notification, and this pane is only on screen while being watched.
    private let poll = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
    @State private var stageStates: [ShakeStage: ShakeStageState] = [:]

    var body: some View {
        Form {
            Section("Pipeline") {
                ForEach(ShakeStage.allCases) { stage in
                    stageRow(stage)
                }

                if let blocked = ShakePipeline.firstBlockedStage(diagnostics: diagnostics.snapshot) {
                    Text("First blocked stage: \(blocked.title). \(blocked.explanation)")
                        .font(.caption)
                        .foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("Counters") {
                Toggle("Record while shaking", isOn: $isRecording)
                    .onChange(of: isRecording) { newValue in
                        ShakeDiagnostics.shared.isRecording = newValue
                    }
                Text("Runs on every mouse-drag event, so leave it off unless you're diagnosing something. Shake is a mid-drag gesture — hold a file while you shake, or nothing reaches the detector at all.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if isRecording {
                    counters
                }
            }

            Section("Trace capture") {
                traceSection
            }

            if isRecording {
                Section("Thresholds a sample is measured against") {
                    let configuration = CursorShakeDetector.shared.activeConfiguration
                    metric("Minimum distance", String(format: "%.0f pt", configuration.minDistance))
                    metric("Minimum speed", String(format: "%.0f pt/s", configuration.minSpeed))
                    metric("Reversals needed", "\(configuration.requiredReversals)")

                    Text("Minimum distance is measured between two consecutive events, so a faster-reporting mouse has to move faster to clear it. Compare it against the largest distance above.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(20)
        .frame(width: 440, height: 760)
        .onReceive(poll) { _ in
            refreshStages()
        }
        .onAppear(perform: refreshStages)
    }

    @ViewBuilder
    private var counters: some View {
        metric("Events received", "\(diagnostics.snapshot.eventsReceived)")
        metric("Event rate", String(format: "%.0f/s", diagnostics.snapshot.eventsPerSecond))
        metric("Rejected — too close", "\(diagnostics.snapshot.belowMinDistance)")
        metric("Rejected — too slow", "\(diagnostics.snapshot.belowMinSpeed)")
        metric("Same direction", "\(diagnostics.snapshot.continuedStroke)")
        metric("Idle resets", "\(diagnostics.snapshot.idleResets)")
        metric("In cooldown", "\(diagnostics.snapshot.coolingDown)")
        metric("Reversals", "\(diagnostics.snapshot.reversals)")
        metric("Fires", "\(diagnostics.snapshot.fires)")
        metric("Largest distance", String(format: "%.1f pt", diagnostics.snapshot.largestDistance))
        metric("Largest speed", String(format: "%.0f pt/s", diagnostics.snapshot.largestSpeed))
        metric("Last sample", diagnostics.snapshot.lastOutcome)
        metric("Clock ratio", String(format: "%.3f", diagnostics.snapshot.clockRatio))

        if diagnostics.snapshot.clockRatio > 0, abs(diagnostics.snapshot.clockRatio - 1) > 0.1 {
            Text("Clock ratio should be ~1.000. It isn't, so every dt the recognizer measures is scaled wrong — and with it every speed, the idle reset and the cooldown.")
                .font(.caption)
                .foregroundColor(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }

        if let dominant = diagnostics.snapshot.dominantRejection {
            Text(dominant)
                .font(.caption)
                .foregroundColor(.orange)
        }

        Button("Reset counters") {
            ShakeDiagnostics.shared.reset()
        }
    }

    /// Recording the raw event stream to a file, so a gesture someone
    /// actually performed can be replayed in a test rather than imagined.
    @ViewBuilder
    private var traceSection: some View {
        if recorder.isRecording {
            HStack {
                Text("Recording \"\(traceLabel)\"")
                Spacer()
                Text("\(recorder.sampleCount) samples")
                    .font(.system(.body, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            Button("Stop and save") {
                recorder.stop()
            }
        } else {
            TextField("What is this gesture? e.g. brisk shake", text: $traceLabel)
            Button("Start recording") {
                recorder.start(label: traceLabel)
            }
            .disabled(traceLabel.trimmingCharacters(in: .whitespaces).isEmpty)
        }

        if let url = recorder.lastWrittenURL {
            HStack {
                Text(url.lastPathComponent)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Reveal") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
        }

        Text("Hold a file and perform the gesture, then stop. Label it honestly — half the value of the corpus is that each trace says what it is.")
            .font(.caption)
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func stageRow(_ stage: ShakeStage) -> some View {
        let state = stageStates[stage] ?? .unknown
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: state.symbol)
                .foregroundColor(state == .ok ? .green : (state == .blocked ? .orange : .secondary))
            VStack(alignment: .leading, spacing: 1) {
                Text(stage.title)
                if state != .ok {
                    Text(stage.explanation)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value)
                .font(.system(.body, design: .monospaced))
                .foregroundColor(.secondary)
        }
    }

    private func refreshStages() {
        let snapshot = diagnostics.snapshot
        stageStates = Dictionary(
            uniqueKeysWithValues: ShakeStage.allCases.map { ($0, ShakePipeline.state(of: $0, diagnostics: snapshot)) }
        )
    }
}
