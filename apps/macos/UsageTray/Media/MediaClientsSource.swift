import Foundation

/// Every MediaRemote client's now playing, from `usagetray-media-clients.pl`
/// running in `/usr/bin/perl` (see `MediaHelper/MediaClients.m`). Restarted
/// with backoff if it dies, like `MediaRemoteAdapterSource`.
final class MediaClientsSource {
    /// Called on the main actor with every change.
    var onChange: (([MediaClient]) -> Void)?

    private let script: URL
    private let binary: URL
    private var process: HelperProcess?
    private var stream = MediaClientsStream()
    private var isRunning = false
    private var restartDelay: TimeInterval = 1
    private var startedAt = Date.distantPast

    init?(bundle: Bundle = .main) {
        guard let script = bundle.url(forResource: "usagetray-media-clients", withExtension: "pl"),
              let frameworks = bundle.privateFrameworksURL
        else {
            return nil
        }
        let binary = frameworks.appendingPathComponent("UsageTrayMediaClients.framework/UsageTrayMediaClients")
        guard FileManager.default.fileExists(atPath: binary.path) else { return nil }
        self.script = script
        self.binary = binary
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        restartDelay = 1
        launch()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        process?.terminate()
        process = nil
        stream = MediaClientsStream()
        onChange?([])
    }

    private func launch() {
        let process = HelperProcess(
            perl: URL(fileURLWithPath: "/usr/bin/perl"),
            arguments: [script.path, binary.path],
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
            Log.media.error("Couldn't start the media clients helper: \(error.localizedDescription, privacy: .public)")
            exited(status: -1)
        }
    }

    private func received(_ line: String) {
        guard isRunning, let clients = stream.feed(line) else { return }
        onChange?(clients)
    }

    private func exited(status: Int32) {
        process = nil
        guard isRunning else { return }
        stream = MediaClientsStream()
        onChange?([])
        if Date().timeIntervalSince(startedAt) > 60 {
            restartDelay = 1
        }
        let delay = restartDelay
        restartDelay = min(restartDelay * 2, 60)
        Log.media.warning("Media clients helper exited (\(status, privacy: .public)); restarting in \(delay, privacy: .public)s.")
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, isRunning, process == nil else { return }
            launch()
        }
    }
}
