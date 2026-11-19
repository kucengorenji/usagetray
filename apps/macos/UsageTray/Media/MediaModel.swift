import AppKit
import Observation
import SwiftUI

/// Now Playing as the notch shows it: the track, its artwork and accent,
/// the app it is playing in, and whether it earns the closed notch's wings.
@Observable
final class MediaModel {
    private(set) var nowPlaying: NowPlaying?
    /// YouTube Music, YouTube, or the app by name — what the player says it
    /// is playing in.
    private(set) var source: MediaSource?
    private(set) var artwork: NSImage?
    private(set) var accent: Color = .white
    private(set) var appIcon: NSImage?
    /// Playing — or paused a moment ago. The wings shouldn't vanish the
    /// instant a track is paused, nor stay forever after.
    private(set) var isLive = false

    /// YouTube Music's queue, as last read. Kept while the queue is hidden
    /// or the notch closed, so showing it again shows this at once while a
    /// fresh read is under way.
    private(set) var queue: [QueueItem] = []
    /// Why there is no queue to show, if there isn't.
    private(set) var queueFailure: YouTubeMusicQueue.Failure?
    /// The queue has been read at least once.
    private(set) var hasReadQueue = false
    /// The Music tab shows the queue under the player. Off until asked for.
    var isQueueShown = false
    @ObservationIgnored private var isReadingQueue = false
    @ObservationIgnored private var queueHash: String?
    @ObservationIgnored private var queueFailures = 0

    /// Reads in a row that may fail before the queue shown is dropped: one
    /// slow answer from a busy browser shouldn't empty it.
    static let queueFailuresBeforeClearing = 3

    /// Called when `isLive` changes.
    @ObservationIgnored var onLiveChange: ((Bool) -> Void)?

    @ObservationIgnored private let system: NowPlayingSource?
    @ObservationIgnored private let clients: MediaClientsSource?
    @ObservationIgnored private var systemNowPlaying: NowPlaying?
    @ObservationIgnored private var youtubeMusicNowPlaying: NowPlaying?
    @ObservationIgnored private var controller: MediaPriority.Controller = .system
    @ObservationIgnored private var lastArtwork: Data?
    @ObservationIgnored private var lastApp: String?
    @ObservationIgnored private var pauseLinger: DispatchWorkItem?

    /// How long the wings stay after a pause.
    static let pauseLingerDelay: TimeInterval = 4

    init(source: NowPlayingSource? = MediaRemoteAdapterSource(), clients: MediaClientsSource? = MediaClientsSource()) {
        system = source
        self.clients = clients
        source?.onChange = { [weak self] nowPlaying in
            self?.systemNowPlaying = nowPlaying
            self?.recompute()
        }
        clients?.onChange = { [weak self] clients in
            // Only while the web app is actually open: a client can outlive
            // the window it came from.
            let open = YouTubeMusicControl.runningApp != nil
            self?.youtubeMusicNowPlaying = open ? clients.first(where: \.isYouTubeMusic)?.nowPlaying : nil
            self?.recompute()
        }
        if source == nil {
            Log.media.warning("No Now Playing helper in this build; media is off.")
        }
    }

    func start() {
        system?.start()
        applyYouTubeMusicPreference()
    }

    func stop() {
        system?.stop()
        clients?.stop()
    }

    /// Settings → Notch → Prefer YouTube Music.
    func applyYouTubeMusicPreference() {
        if NotchPreferences.prefersYouTubeMusic {
            clients?.start()
        } else {
            clients?.stop()
            youtubeMusicNowPlaying = nil
            recompute()
        }
    }

    /// YouTube Music is shown but can only be reached through its buttons,
    /// and Accessibility isn't granted — Settings says so.
    var youtubeMusicNeedsAccessibility: Bool {
        controller == .youtubeMusicApp && !YouTubeMusicControl.isTrusted
    }

    /// What is shown, and who is controlled: `MediaPriority` decides.
    private func recompute() {
        let browserMedia = systemNowPlaying.map { MediaSource.browsers.contains($0.bundleIdentifier) } ?? false
        let choice = MediaPriority.choose(
            system: systemNowPlaying,
            youtubeMusic: youtubeMusicNowPlaying,
            prefersYouTubeMusic: NotchPreferences.prefersYouTubeMusic,
            hasYouTubeTab: browserMedia && YouTubeMusicControl.browserShowsYouTube()
        )
        controller = choice.controller
        if source != choice.source {
            source = choice.source
        }
        update(choice.nowPlaying)
    }

    /// The name shown under the artist.
    var sourceName: String? {
        switch source {
        case .youtubeMusic: "YouTube Music"
        case .youtube: "YouTube"
        case let .app(bundleIdentifier):
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
                .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
        case nil: nil
        }
    }

    /// Paused YouTube Music stays controllable from Home.
    var hasHomeControls: Bool {
        source == .youtubeMusic && nowPlaying != nil
    }

    // MARK: - Commands

    func togglePlayPause() {
        perform(.togglePlayPause)
    }

    func next() {
        perform(.nextTrack)
    }

    func previous() {
        perform(.previousTrack)
    }

    func seek(to position: TimeInterval) {
        perform(.seek(to: position))
    }

    private func perform(_ command: MediaCommand) {
        switch controller {
        case .system:
            system?.perform(command)
        case .youtubeMusicApp:
            let button: YouTubeMusicControl.Button? = switch command {
            case .togglePlayPause: .playPause
            case .nextTrack: .next
            case .previousTrack: .previous
            // Not through Accessibility yet: the seek slider's value isn't
            // settable in a way that was verified.
            case .seek: nil
            }
            if let button, !YouTubeMusicControl.press(button) {
                Log.media.warning("Couldn't press YouTube Music's button — Accessibility not granted, or its player changed.")
            }
        }
    }

    /// Whether the scrubber can seek what is shown.
    var canSeek: Bool {
        controller == .system
    }

    /// Brings the app that is playing to the front.
    func openSourceApp() {
        guard let url = appURL else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: - Queue

    /// Only YouTube Music has a queue that can be read.
    var hasQueue: Bool {
        source == .youtubeMusic && queueBrowser != nil
    }

    /// The browser the YouTube Music web app runs in.
    private var queueBrowser: String? {
        YouTubeMusicControl.runningApp?.bundleIdentifier.flatMap(YouTubeMusicQueue.browser(ofWebApp:))
    }

    /// Reads the queue again, off the main actor; skipped while a read is
    /// still under way. Pictures the page hasn't loaded yet are filled in
    /// from earlier reads, and the rest fetched ahead.
    func refreshQueue() async {
        guard !isReadingQueue else { return }
        guard let browser = queueBrowser else {
            queue = []
            queueFailure = .unavailable
            hasReadQueue = true
            return
        }
        isReadingQueue = true
        defer { isReadingQueue = false }
        let known = queueHash
        let result = await Task.detached(priority: .userInitiated) { () -> Result<YouTubeMusicQueue.Read, YouTubeMusicQueue.Failure> in
            YouTubeMusicQueue.read(browser: browser, known: known).map { read in
                guard case let .changed(items, hash) = read else { return read }
                return .changed(QueueArtworkCache.shared.fillIn(items), hash: hash)
            }
        }.value
        switch result {
        case .success(.unchanged):
            queueFailures = 0
            queueFailure = nil
        case let .success(.changed(items, hash)):
            queueHash = hash
            queueFailures = 0
            queueFailure = nil
            if items != queue {
                queue = items
                QueueArtworkCache.shared.prefetch(items.compactMap(\.thumbnail))
            }
        case let .failure(failure):
            queueHash = nil
            queueFailures += 1
            if queue.isEmpty || queueFailures >= Self.queueFailuresBeforeClearing {
                queue = []
                queueFailure = failure
            }
        }
        hasReadQueue = true
    }

    /// Plays a song from the queue, then reads the queue again to show it
    /// playing.
    func play(_ item: QueueItem) async {
        guard let browser = queueBrowser else { return }
        let index = item.index
        await Task.detached(priority: .userInitiated) { YouTubeMusicQueue.play(index: index, browser: browser) }.value
        try? await Task.sleep(for: .milliseconds(400))
        await refreshQueue()
    }

    // MARK: - Updates

    private func update(_ new: NowPlaying?) {
        if new?.title != nowPlaying?.title || new?.bundleIdentifier != nowPlaying?.bundleIdentifier {
            let app = new?.bundleIdentifier ?? "-"
            Log.media.info("Now playing: \(new?.title ?? "nothing", privacy: .private) in \(app, privacy: .public)")
        }
        nowPlaying = new

        if new?.artworkData != lastArtwork {
            lastArtwork = new?.artworkData
            artwork = new?.artworkData.flatMap(NSImage.init(data:))
            let pixels = artwork.map { ArtworkAccent.pixels(of: $0) } ?? []
            accent = ArtworkAccent.accent(of: pixels).map { Color(.sRGB, red: $0.red, green: $0.green, blue: $0.blue) } ?? .white
        }

        let app = new.map { $0.parentBundleIdentifier ?? $0.bundleIdentifier }
        if app != lastApp {
            lastApp = app
            appIcon = appURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
        }

        updateLive()
    }

    private var appURL: URL? {
        guard let nowPlaying else { return nil }
        let workspace = NSWorkspace.shared
        return workspace.urlForApplication(withBundleIdentifier: nowPlaying.bundleIdentifier)
            ?? nowPlaying.parentBundleIdentifier.flatMap(workspace.urlForApplication(withBundleIdentifier:))
    }

    private func updateLive() {
        let playing = nowPlaying?.isPlaying ?? false
        if playing {
            pauseLinger?.cancel()
            pauseLinger = nil
            setLive(true)
        } else if nowPlaying == nil {
            pauseLinger?.cancel()
            pauseLinger = nil
            setLive(false)
        } else if isLive, pauseLinger == nil {
            let work = DispatchWorkItem { [weak self] in
                self?.pauseLinger = nil
                self?.setLive(false)
            }
            pauseLinger = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.pauseLingerDelay, execute: work)
        }
    }

    private func setLive(_ live: Bool) {
        guard live != isLive else { return }
        isLive = live
        onLiveChange?(live)
    }
}
