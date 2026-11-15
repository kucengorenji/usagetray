import Foundation

/// Where Now Playing comes from (`v1-notch.md` D12). One implementation
/// today; behind a protocol because the one there is depends on how Apple
/// treats a private framework next year.
protocol NowPlayingSource: AnyObject {
    /// Called on the main actor with every change; nil means nothing is
    /// playing.
    var onChange: ((NowPlaying?) -> Void)? { get set }
    func start()
    func stop()
    func perform(_ command: MediaCommand)
}

/// Now Playing through mediaremote-adapter: `/usr/bin/perl`, which macOS
/// still lets read MediaRemote, runs the bundled script, which loads the
/// bundled framework and streams JSON lines (`ThirdParty/mediaremote-adapter`).
final class MediaRemoteAdapterSource: NowPlayingSource {
    var onChange: ((NowPlaying?) -> Void)?

    private let script: URL
    private let framework: URL
    private var process: AdapterProcess?
    private var stream = NowPlayingStream()
    private var isRunning = false
    private var restartDelay: TimeInterval = MediaRemoteAdapterSource.initialRestartDelay
    private var startedAt = Date.distantPast

    private static let initialRestartDelay: TimeInterval = 1
    private static let maximumRestartDelay: TimeInterval = 60
    /// A helper that ran this long before dying earns a quick restart again.
    private static let healthyRun: TimeInterval = 60

    /// Nil when the app was built without the adapter's files.
    init?(bundle: Bundle = .main) {
        guard let script = bundle.url(forResource: "mediaremote-adapter", withExtension: "pl"),
              let frameworks = bundle.privateFrameworksURL
        else {
            return nil
        }
        let framework = frameworks.appendingPathComponent("MediaRemoteAdapter.framework")
        guard FileManager.default.fileExists(atPath: framework.path) else { return nil }
        self.script = script
        self.framework = framework
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        restartDelay = Self.initialRestartDelay
        launch()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        process?.terminate()
        process = nil
        stream = NowPlayingStream()
        onChange?(nil)
    }

    func perform(_ command: MediaCommand) {
        let arguments: [String] = switch command {
        case .togglePlayPause: ["send", "2"]
        case .nextTrack: ["send", "4"]
        case .previousTrack: ["send", "5"]
        case let .seek(to: position): ["seek", String(Int64(max(0, position) * 1_000_000))]
        }
        AdapterProcess.runOnce(perl: Self.perl, arguments: [script.path, framework.path] + arguments)
    }

    private static let perl = URL(fileURLWithPath: "/usr/bin/perl")

    private func launch() {
        // A small debounce folds the bursts a track change produces into one
        // update.
        let arguments = [script.path, framework.path, "stream", "--micros", "--debounce=60"]
        let process = AdapterProcess(
            perl: Self.perl,
            arguments: arguments,
            onLine: { [weak self] line in
                DispatchQueue.main.async { self?.received(line) }
            },
            onExit: { [weak self] status in
                DispatchQueue.main.async { self?.exited(status: status) }
            }
        )
        self.process = process
        startedAt = Date()
        do {
            try process.run()
        } catch {
            Log.media.error("Couldn't start the Now Playing helper: \(error.localizedDescription, privacy: .public)")
            exited(status: -1)
        }
    }

    private func received(_ line: String) {
        guard isRunning, let update = stream.feed(line) else { return }
        onChange?(update.nowPlaying)
    }

    /// The helper died — Apple broke something, perl was killed, the Mac
    /// slept. Restart it, backing off if it keeps dying straight away.
    private func exited(status: Int32) {
        process = nil
        guard isRunning else { return }
        stream = NowPlayingStream()
        onChange?(nil)

        if Date().timeIntervalSince(startedAt) > Self.healthyRun {
            restartDelay = Self.initialRestartDelay
        }
        // A local, not the property: os.Logger interpolation is an
        // autoclosure, and SwiftFormat strips the `self.` it would need.
        let delay = restartDelay
        Log.media.warning("Now Playing helper exited (\(status, privacy: .public)); restarting in \(delay, privacy: .public)s.")
        restartDelay = min(restartDelay * 2, Self.maximumRestartDelay)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, isRunning, process == nil else { return }
            launch()
        }
    }
}

/// The helper process and its pipe. Nonisolated: the pipe's handler and
/// the termination handler run on background queues.
///
/// Unchecked Sendable: `buffer` is touched only from the pipe's own serial
/// handler queue, and everything else is immutable after init.
private final nonisolated class AdapterProcess: @unchecked Sendable {
    private let process = Process()
    private let output = Pipe()
    private var buffer = LineBuffer()

    init(perl: URL, arguments: [String], onLine: @escaping @Sendable (String) -> Void, onExit: @escaping @Sendable (Int32) -> Void) {
        process.executableURL = perl
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else { return }
            for line in buffer.append(data) {
                onLine(line)
            }
        }
        process.terminationHandler = { [output] process in
            output.fileHandleForReading.readabilityHandler = nil
            onExit(process.terminationStatus)
        }
    }

    func run() throws {
        try process.run()
    }

    func terminate() {
        output.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
        if process.isRunning {
            process.terminate()
        }
    }

    /// A one-off command: `send`, `seek`. Fire and forget.
    static func runOnce(perl: URL, arguments: [String]) {
        let process = Process()
        process.executableURL = perl
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            Log.media.error("Couldn't send a media command: \(error.localizedDescription, privacy: .public)")
        }
    }
}
