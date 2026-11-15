import Foundation

/// Where the media is playing, as the user thinks of it — YouTube Music and
/// YouTube are both "Google Chrome" to the system, and very different things
/// to the person listening.
nonisolated enum MediaSource: Equatable, Sendable {
    case youtubeMusic
    case youtube
    /// Anything else, by the app's own bundle identifier.
    case app(bundleIdentifier: String)

    /// The YouTube Music web app's ID. Chromium derives an installed web
    /// app's ID from its manifest, so it is the same in every Chromium
    /// browser — `com.google.Chrome.app.<id>`, `com.brave.Browser.app.<id>`…
    static let youtubeMusicWebAppID = "cinhimbnkkaeohfgghhklpknlkffjgod"

    /// Desktop YouTube Music apps that report to the system as themselves.
    static let youtubeMusicDesktopApps: Set<String> = [
        "com.github.th-ch.youtube-music",
        "com.github.th-ch.pear-desktop"
    ]

    static let browsers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
        "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser",
        "com.apple.Safari", "org.mozilla.firefox", "com.vivaldi.Vivaldi", "com.operasoftware.Opera"
    ]

    /// `hasYouTubeTab`: a browser tab on youtube.com is open, so media from
    /// that browser is taken to be YouTube.
    static func classify(bundleIdentifier: String, hasYouTubeTab: Bool) -> MediaSource {
        if bundleIdentifier.hasSuffix(".app.\(youtubeMusicWebAppID)") || youtubeMusicDesktopApps.contains(bundleIdentifier) {
            return .youtubeMusic
        }
        if browsers.contains(bundleIdentifier), hasYouTubeTab {
            return .youtube
        }
        return .app(bundleIdentifier: bundleIdentifier)
    }
}

/// Which player the notch shows and controls.
nonisolated enum MediaPriority {
    /// Who receives the notch's play / pause / skip.
    enum Controller: Equatable, Sendable {
        /// The system's now-playing app, through MediaRemote.
        case system
        /// The YouTube Music web app's own buttons, through Accessibility.
        case youtubeMusicApp
    }

    struct Choice: Equatable, Sendable {
        let nowPlaying: NowPlaying?
        let source: MediaSource?
        let controller: Controller
    }

    /// While the YouTube Music app is open with a track — playing or paused
    /// — it is what the notch shows and controls, whatever else played more
    /// recently. Only without it does the notch follow the system's
    /// now-playing app (a YouTube video, Spotify…).
    ///
    /// When the system's now-playing app *is* YouTube Music, its report is
    /// used — it carries the artwork — and MediaRemote reaches it, since it
    /// is the session the browser considers active. Otherwise YouTube
    /// Music's own buttons are pressed: MediaRemote would reach the YouTube
    /// video instead.
    static func choose(
        system: NowPlaying?,
        youtubeMusic: NowPlaying?,
        prefersYouTubeMusic: Bool,
        hasYouTubeTab: Bool
    ) -> Choice {
        let systemSource = system.map {
            MediaSource.classify(bundleIdentifier: $0.bundleIdentifier, hasYouTubeTab: hasYouTubeTab)
        }
        guard prefersYouTubeMusic, let youtubeMusic else {
            return Choice(nowPlaying: system, source: systemSource, controller: .system)
        }
        if systemSource == .youtubeMusic, let system {
            return Choice(nowPlaying: system, source: .youtubeMusic, controller: .system)
        }
        return Choice(nowPlaying: youtubeMusic, source: .youtubeMusic, controller: .youtubeMusicApp)
    }
}
