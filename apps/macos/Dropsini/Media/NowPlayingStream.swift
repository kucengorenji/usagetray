import Foundation

/// Reads mediaremote-adapter's `stream --micros` output, one JSON line at a
/// time, into the current `NowPlaying`.
///
/// Each line is `{"type":"data","diff":Bool,"payload":{…}}`. A non-diff
/// payload is the whole state; a diff payload carries only the keys that
/// changed, with `null` for a key that went away. An empty state means
/// nothing is playing.
nonisolated struct NowPlayingStream {
    private var state: [String: Any] = [:]

    /// The state after this line, or nil if the line wasn't a data line
    /// (malformed, partial, or another type) and changed nothing.
    mutating func feed(_ line: String) -> Update? {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["type"] as? String == "data",
              let payload = object["payload"] as? [String: Any]
        else {
            return nil
        }

        if object["diff"] as? Bool == true {
            for (key, value) in payload {
                if value is NSNull {
                    state.removeValue(forKey: key)
                } else {
                    state[key] = value
                }
            }
        } else {
            state = payload.filter { !($0.value is NSNull) }
        }
        return Update(nowPlaying: Self.nowPlaying(from: state))
    }

    /// A wrapper so "nothing playing" (nil inside) differs from "nothing
    /// changed" (nil outside).
    struct Update: Equatable, Sendable {
        let nowPlaying: NowPlaying?
    }

    static func nowPlaying(from state: [String: Any]) -> NowPlaying? {
        guard let bundle = state["bundleIdentifier"] as? String,
              let title = state["title"] as? String, !title.isEmpty
        else {
            return nil
        }
        let micros = { (key: String) -> TimeInterval? in
            (state[key] as? NSNumber).map { $0.doubleValue / 1_000_000 }
        }
        return NowPlaying(
            bundleIdentifier: bundle,
            parentBundleIdentifier: state["parentApplicationBundleIdentifier"] as? String,
            title: title,
            artist: (state["artist"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            album: (state["album"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            duration: micros("durationMicros"),
            elapsedTime: micros("elapsedTimeMicros"),
            timestamp: micros("timestampEpochMicros").map { Date(timeIntervalSince1970: $0) },
            playbackRate: (state["playbackRate"] as? NSNumber)?.doubleValue ?? 1,
            isPlaying: state["playing"] as? Bool ?? false,
            artworkData: (state["artworkData"] as? String).flatMap { Data(base64Encoded: $0) },
            contentIdentifier: state["contentItemIdentifier"] as? String
        )
    }
}

/// Splits a byte stream into lines. The adapter's lines can be hundreds of
/// kilobytes (artwork, base64) and arrive in pieces.
nonisolated struct LineBuffer {
    private var pending = Data()

    mutating func append(_ data: Data) -> [String] {
        pending.append(data)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
            let line = pending[pending.startIndex ..< newline]
            pending.removeSubrange(pending.startIndex ... newline)
            if let text = String(data: line, encoding: .utf8), !text.isEmpty {
                lines.append(text)
            }
        }
        return lines
    }
}
