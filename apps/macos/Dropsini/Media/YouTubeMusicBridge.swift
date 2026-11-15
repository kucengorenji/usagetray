import AppKit

/// YouTube Music, found and driven in the browser it runs in.
///
/// MediaRemote can't do this. The YouTube Music web app and a YouTube tab
/// live in the same browser process, and a command sent to either goes to
/// whichever media session the browser considers active — measured: a
/// "play" aimed at YouTube Music started a paused YouTube video instead. So
/// the YouTube Music page is read and controlled with JavaScript the browser
/// runs on our behalf, over Apple Events.
///
/// That needs two things from the user, and the bridge reports which is
/// missing: Automation permission for the browser, and the browser's own
/// View → Developer → Allow JavaScript from Apple Events.
final class YouTubeMusicBridge {
    var onChange: ((YouTubeMusicScan) -> Void)?
    private(set) var scan = YouTubeMusicScan(status: .idle)

    /// Chromium browsers with Chrome's scripting dictionary.
    static let browsers = ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac"]

    private let runner = AppleScriptRunner()
    private var timer: Timer?
    private var isRunning = false
    private var isScanning = false
    private var artworkURL = ""
    private var artworkData: Data?

    /// Often enough that the notch keeps up with a track change; elapsed
    /// time between scans is interpolated, not polled.
    static let interval: TimeInterval = 1.5
    /// After the user said no, or JavaScript is off: check now and then for
    /// a change of heart, without hammering.
    static let blockedInterval: TimeInterval = 10

    func start() {
        guard !isRunning else { return }
        isRunning = true
        scheduleScan(after: 0)
    }

    func stop() {
        isRunning = false
        timer?.invalidate()
        timer = nil
        publish(YouTubeMusicScan(status: .idle))
    }

    func perform(_ command: MediaCommand) {
        guard let browser = runningBrowser else { return }
        let script = YouTubeMusicTab.commandAppleScript(browser: browser, pageScript: YouTubeMusicTab.commandScript(command))
        runner.run(script) { [weak self] _ in
            // Read the result back straight away rather than at the next tick.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self?.scanNow() }
        }
    }

    private var runningBrowser: String? {
        Self.browsers.first { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
    }

    private func scheduleScan(after delay: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: max(delay, 0.01), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.scanNow() }
        }
    }

    private func scanNow() {
        guard isRunning else { return }
        // Never launch a browser by scripting it.
        guard let browser = runningBrowser else {
            publish(YouTubeMusicScan(status: .idle))
            scheduleScan(after: Self.interval)
            return
        }
        guard !isScanning else { return }
        isScanning = true
        let script = YouTubeMusicTab.scanAppleScript(browser: browser, pageScript: YouTubeMusicTab.stateScript(knownArtwork: artworkURL))
        let capturedAt = Date()
        runner.run(script) { [weak self] result in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                isScanning = false
                guard isRunning else { return }
                let next = reading(from: result, browser: browser, capturedAt: capturedAt)
                publish(next)
                scheduleScan(after: next.status == .ok ? Self.interval : Self.blockedInterval)
            }
        }
    }

    private func reading(from result: Result<String, AppleScriptRunner.Failure>, browser: String, capturedAt: Date) -> YouTubeMusicScan {
        switch result {
        case let .failure(failure):
            switch failure {
            case .notAuthorized: return YouTubeMusicScan(status: .notAuthorized)
            case .javascriptDisabled: return YouTubeMusicScan(status: .javascriptDisabled)
            case let .other(message):
                Log.media.warning("YouTube Music scan failed: \(message, privacy: .public)")
                return YouTubeMusicScan(status: .ok)
            }
        case let .success(reply):
            guard let parts = YouTubeMusicTab.splitReply(reply) else { return YouTubeMusicScan(status: .ok) }
            var next = YouTubeMusicScan(tab: nil, hasYouTubeTab: parts.hasYouTubeTab, status: .ok)
            guard parts.hasMusicTab, let reading = YouTubeMusicTab.parse(parts.json, browser: browser, capturedAt: capturedAt) else {
                return next
            }
            if reading.artworkURL != artworkURL, let data = reading.artworkData {
                artworkURL = reading.artworkURL
                artworkData = data
            }
            next.tab = reading.nowPlaying
            if reading.artworkURL == artworkURL {
                next.tab?.artworkData = artworkData
            }
            return next
        }
    }

    private func publish(_ next: YouTubeMusicScan) {
        guard next != scan else { return }
        scan = next
        onChange?(next)
    }
}

/// Runs AppleScript off the main thread, one script at a time.
///
/// Unchecked Sendable: `NSAppleScript` isn't thread-safe, so every script
/// is compiled and run on the one serial queue and nowhere else.
final nonisolated class AppleScriptRunner: @unchecked Sendable {
    enum Failure: Error, Equatable {
        case notAuthorized
        case javascriptDisabled
        case other(String)
    }

    private let queue = DispatchQueue(label: "com.mikelrisyad.dropsini.applescript", qos: .utility)

    func run(_ source: String, completion: @escaping @Sendable (Result<String, Failure>) -> Void) {
        queue.async {
            var error: NSDictionary?
            let output = NSAppleScript(source: source)?.executeAndReturnError(&error)
            if let error {
                completion(.failure(Self.failure(from: error)))
            } else {
                completion(.success(output?.stringValue ?? ""))
            }
        }
    }

    static func failure(from error: NSDictionary) -> Failure {
        let number = error[NSAppleScript.errorNumber] as? Int ?? 0
        let message = error[NSAppleScript.errorMessage] as? String ?? ""
        // -1743: the user refused, or hasn't yet been asked, to let this app
        // control the browser. 12, with this message: the browser's own
        // switch for JavaScript from Apple Events is off.
        if number == -1743 { return .notAuthorized }
        if message.localizedCaseInsensitiveContains("JavaScript") { return .javascriptDisabled }
        return .other("\(number): \(message)")
    }
}
