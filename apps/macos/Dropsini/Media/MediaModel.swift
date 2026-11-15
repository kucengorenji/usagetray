import AppKit
import Observation
import SwiftUI

/// Now Playing as the notch shows it: the track, its artwork and accent,
/// the app it is playing in, and whether it earns the closed notch's wings.
@Observable
final class MediaModel {
    private(set) var nowPlaying: NowPlaying?
    private(set) var artwork: NSImage?
    private(set) var accent: Color = .white
    private(set) var appIcon: NSImage?
    /// Playing — or paused a moment ago. The wings shouldn't vanish the
    /// instant a track is paused, nor stay forever after.
    private(set) var isLive = false

    /// Called when `isLive` changes.
    @ObservationIgnored var onLiveChange: ((Bool) -> Void)?

    @ObservationIgnored private let source: NowPlayingSource?
    @ObservationIgnored private var lastArtwork: Data?
    @ObservationIgnored private var lastApp: String?
    @ObservationIgnored private var pauseLinger: DispatchWorkItem?

    /// How long the wings stay after a pause.
    static let pauseLingerDelay: TimeInterval = 4

    init(source: NowPlayingSource? = MediaRemoteAdapterSource()) {
        self.source = source
        source?.onChange = { [weak self] nowPlaying in self?.update(nowPlaying) }
        if source == nil {
            Log.media.warning("No Now Playing helper in this build; media is off.")
        }
    }

    func start() {
        source?.start()
    }

    func stop() {
        source?.stop()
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
        source?.perform(command)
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
