import Foundation

/// What is playing, from whichever app is reporting it to the system.
nonisolated struct NowPlaying: Equatable, Sendable {
    var bundleIdentifier: String
    /// The app that owns a web app or helper (a Chrome PWA's Chrome), when
    /// the reporter isn't the app the user thinks of.
    var parentBundleIdentifier: String?
    var title: String
    var artist: String?
    var album: String?
    var duration: TimeInterval?
    /// Elapsed time as of `timestamp`; see `elapsed(at:)`.
    var elapsedTime: TimeInterval?
    var timestamp: Date?
    var playbackRate: Double
    var isPlaying: Bool
    var artworkData: Data?
    /// Changes when the track does, even if the title doesn't.
    var contentIdentifier: String?

    /// Elapsed time now, computed from the last report rather than counted
    /// by a timer: a report arrives only when something changes, and the
    /// position in between is the reported one plus the time since, at the
    /// playback rate.
    func elapsed(at now: Date) -> TimeInterval {
        guard let elapsedTime else { return 0 }
        var position = elapsedTime
        if isPlaying, let timestamp {
            position += max(0, now.timeIntervalSince(timestamp)) * playbackRate
        }
        if let duration, duration > 0 {
            position = min(position, duration)
        }
        return max(0, position)
    }

    /// 0…1 through the track, or nil when its length isn't known.
    func progress(at now: Date) -> Double? {
        guard let duration, duration > 0 else { return nil }
        return elapsed(at: now) / duration
    }
}

/// Commands a media player can be sent.
nonisolated enum MediaCommand: Equatable, Sendable {
    case togglePlayPause
    case nextTrack
    case previousTrack
    case seek(to: TimeInterval)
}
