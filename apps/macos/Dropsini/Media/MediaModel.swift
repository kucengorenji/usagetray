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
    /// Whether the YouTube Music bridge works, for Settings to explain.
    private(set) var youtubeMusicStatus: YouTubeMusicBridgeStatus = .idle
    private(set) var artwork: NSImage?
    private(set) var accent: Color = .white
    private(set) var appIcon: NSImage?
    /// Playing — or paused a moment ago. The wings shouldn't vanish the
    /// instant a track is paused, nor stay forever after.
    private(set) var isLive = false

    /// Called when `isLive` changes.
    @ObservationIgnored var onLiveChange: ((Bool) -> Void)?

    @ObservationIgnored private let system: NowPlayingSource?
    @ObservationIgnored private let youtubeMusic: YouTubeMusicBridge?
    @ObservationIgnored private var systemNowPlaying: NowPlaying?
    @ObservationIgnored private var youtubeMusicScan = YouTubeMusicScan(status: .idle)
    @ObservationIgnored private var controller: MediaPriority.Controller = .system
    @ObservationIgnored private var lastArtwork: Data?
    @ObservationIgnored private var lastApp: String?
    @ObservationIgnored private var pauseLinger: DispatchWorkItem?

    /// How long the wings stay after a pause.
    static let pauseLingerDelay: TimeInterval = 4

    init(source: NowPlayingSource? = MediaRemoteAdapterSource(), youtubeMusic: YouTubeMusicBridge? = YouTubeMusicBridge()) {
        system = source
        self.youtubeMusic = youtubeMusic
        source?.onChange = { [weak self] nowPlaying in
            self?.systemNowPlaying = nowPlaying
            self?.recompute()
        }
        youtubeMusic?.onChange = { [weak self] scan in
            self?.youtubeMusicScan = scan
            self?.youtubeMusicStatus = scan.status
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
        youtubeMusic?.stop()
    }

    /// Settings → Notch → Prefer YouTube Music.
    func applyYouTubeMusicPreference() {
        if NotchPreferences.prefersYouTubeMusic {
            youtubeMusic?.start()
        } else {
            youtubeMusic?.stop()
        }
    }

    /// What is shown, and who is controlled: `MediaPriority` decides.
    private func recompute() {
        let choice = MediaPriority.choose(
            system: systemNowPlaying,
            youtubeMusicTab: youtubeMusicScan.tab,
            prefersYouTubeMusic: NotchPreferences.prefersYouTubeMusic,
            hasYouTubeTab: youtubeMusicScan.hasYouTubeTab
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
        case .system: system?.perform(command)
        case .youtubeMusicTab: youtubeMusic?.perform(command)
        }
    }

    /// Brings the app that is playing to the front.
    func openSourceApp() {
        guard let url = appURL else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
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
