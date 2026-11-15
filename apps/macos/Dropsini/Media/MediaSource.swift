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
    /// Who receives the notch's play / pause / skip / seek.
    enum Controller: Equatable, Sendable {
        /// The system's now-playing app, through MediaRemote.
        case system
        /// The YouTube Music tab, through the browser.
        case youtubeMusicTab
    }

    struct Choice: Equatable, Sendable {
        let nowPlaying: NowPlaying?
        let source: MediaSource?
        let controller: Controller
    }

    /// While YouTube Music is open, it is what the notch shows and controls,
    /// whatever else is playing.
    ///
    /// When the system is already reporting the same track — the web app or
    /// a music.youtube.com tab is the now-playing app — the system's report
    /// is used, since it carries the artwork, and MediaRemote controls it.
    /// Otherwise the tab's own state is shown and the tab is controlled
    /// directly, because MediaRemote would send the command to whatever
    /// Chrome considers active, which is often a YouTube video instead.
    static func choose(
        system: NowPlaying?,
        youtubeMusicTab: NowPlaying?,
        prefersYouTubeMusic: Bool,
        hasYouTubeTab: Bool
    ) -> Choice {
        let systemSource = system.map {
            MediaSource.classify(bundleIdentifier: $0.bundleIdentifier, hasYouTubeTab: hasYouTubeTab)
        }
        guard prefersYouTubeMusic, let tab = youtubeMusicTab else {
            return Choice(nowPlaying: system, source: systemSource, controller: .system)
        }
        if let system, system.title == tab.title {
            return Choice(nowPlaying: system, source: .youtubeMusic, controller: .system)
        }
        return Choice(nowPlaying: tab, source: .youtubeMusic, controller: .youtubeMusicTab)
    }
}
