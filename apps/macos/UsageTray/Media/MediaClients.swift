import Foundation

/// One app registered with MediaRemote, and what it last reported.
nonisolated struct MediaClient: Equatable, Sendable {
    let bundleIdentifier: String
    let displayName: String?
    /// Nil when the client has nothing with a title.
    let nowPlaying: NowPlaying?

    var isYouTubeMusic: Bool {
        MediaSource.classify(bundleIdentifier: bundleIdentifier, hasYouTubeTab: false) == .youtubeMusic
    }
}

/// Reads `usagetray-media-clients.pl`'s output: one line per change,
/// `{"clients":[{bundleIdentifier, displayName, title, artist, album,
/// duration, elapsedTime, timestamp, playbackRate, artworkData?}]}`, times in
/// seconds. Artwork is sent once per new cover, so it is remembered here.
nonisolated struct MediaClientsStream {
    private var artwork: [String: Data] = [:]

    mutating func feed(_ line: String) -> [MediaClient]? {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = object["clients"] as? [[String: Any]]
        else {
            return nil
        }
        return entries.compactMap { entry in
            guard let bundle = entry["bundleIdentifier"] as? String else { return nil }
            if let encoded = entry["artworkData"] as? String, let bytes = Data(base64Encoded: encoded) {
                artwork[bundle] = bytes
            }
            return MediaClient(
                bundleIdentifier: bundle,
                displayName: entry["displayName"] as? String,
                nowPlaying: Self.nowPlaying(from: entry, bundle: bundle, artwork: artwork[bundle])
            )
        }
    }

    static func nowPlaying(from entry: [String: Any], bundle: String, artwork: Data?) -> NowPlaying? {
        guard let title = entry["title"] as? String, !title.isEmpty else { return nil }
        let number = { (key: String) -> Double? in (entry[key] as? NSNumber)?.doubleValue }
        let text = { (key: String) -> String? in (entry[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let rate = number("playbackRate") ?? 0
        let duration = number("duration") ?? 0
        return NowPlaying(
            bundleIdentifier: bundle,
            title: title,
            artist: text("artist"),
            album: text("album"),
            duration: duration > 0 ? duration : nil,
            elapsedTime: number("elapsedTime"),
            timestamp: number("timestamp").map { Date(timeIntervalSince1970: $0) },
            playbackRate: rate > 0 ? rate : 1,
            isPlaying: rate > 0,
            artworkData: artwork
        )
    }
}
