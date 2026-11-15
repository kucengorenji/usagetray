import Foundation

/// What a scan of the browsers found.
nonisolated struct YouTubeMusicScan: Equatable, Sendable {
    /// The YouTube Music tab's player, if a tab is open and has a track.
    var tab: NowPlaying?
    /// Some tab is on youtube.com proper, so browser media is YouTube.
    var hasYouTubeTab = false
    var status: YouTubeMusicBridgeStatus = .ok

    static let empty = YouTubeMusicScan()
}

nonisolated enum YouTubeMusicBridgeStatus: Equatable, Sendable {
    case ok
    /// Off in Settings, or no supported browser is running.
    case idle
    /// The user hasn't allowed Dropsini to control the browser
    /// (System Settings → Privacy & Security → Automation).
    case notAuthorized
    /// The browser's View → Developer → Allow JavaScript from Apple Events
    /// is off.
    case javascriptDisabled
}

/// The YouTube Music page, read and driven with JavaScript the browser runs
/// for us. The page's own Media Session metadata is the clean source for
/// title, artist, album and artwork; the `<video>` element for time.
nonisolated enum YouTubeMusicTab {
    /// Reads the player. `knownArtwork` is the artwork URL whose image the
    /// app already has: the page fetches a new cover once, in the
    /// background, and hands its bytes back on a later scan.
    static func stateScript(knownArtwork: String) -> String {
        """
        (() => {
          const v = document.querySelector('video');
          const m = navigator.mediaSession && navigator.mediaSession.metadata;
          const bar = document.querySelector('ytmusic-player-bar');
          const barTitle = bar && bar.querySelector('.title');
          const title = (m && m.title) || (barTitle ? barTitle.textContent.trim() : '');
          const art = m && m.artwork && m.artwork.length ? m.artwork[m.artwork.length - 1].src : '';
          const known = '\(knownArtwork.replacingOccurrences(of: "'", with: ""))';
          if (art && art !== known && window.__dropsiniArt !== art) {
            window.__dropsiniArt = art;
            window.__dropsiniArtData = null;
            fetch(art).then(r => r.blob()).then(b => new Promise(done => {
              const reader = new FileReader();
              reader.onload = () => done(reader.result);
              reader.readAsDataURL(b);
            })).then(d => { if (window.__dropsiniArt === art) window.__dropsiniArtData = d; }).catch(() => {});
          }
          const artData = art && art !== known && window.__dropsiniArt === art ? window.__dropsiniArtData : null;
          return JSON.stringify({
            title: title, artist: m ? m.artist : '', album: m ? m.album : '',
            artwork: art, artworkData: artData,
            time: v ? v.currentTime : 0,
            duration: v && isFinite(v.duration) ? v.duration : 0,
            paused: v ? v.paused : true
          });
        })()
        """
    }

    static func commandScript(_ command: MediaCommand) -> String {
        switch command {
        case .togglePlayPause:
            """
            (() => {
              const b = document.querySelector('ytmusic-player-bar #play-pause-button');
              if (b) { b.click(); return 'ok'; }
              const v = document.querySelector('video');
              if (!v) return 'none';
              if (v.paused) { v.play(); } else { v.pause(); }
              return 'ok';
            })()
            """
        case .nextTrack:
            "(() => { const b = document.querySelector('ytmusic-player-bar .next-button'); if (b) b.click(); return 'ok'; })()"
        case .previousTrack:
            "(() => { const b = document.querySelector('ytmusic-player-bar .previous-button'); if (b) b.click(); return 'ok'; })()"
        case let .seek(to: position):
            "(() => { const v = document.querySelector('video'); if (v) v.currentTime = \(max(0, position)); return 'ok'; })()"
        }
    }

    /// The parsed state, plus the artwork URL and bytes if the page sent
    /// them this time.
    struct Reading: Equatable, Sendable {
        var nowPlaying: NowPlaying?
        var artworkURL: String
        var artworkData: Data?
    }

    static func parse(_ json: String, browser: String, capturedAt: Date) -> Reading? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        let artworkURL = object["artwork"] as? String ?? ""
        let artworkData = (object["artworkData"] as? String).flatMap(decodeDataURL)
        guard let title = object["title"] as? String, !title.isEmpty else {
            return Reading(nowPlaying: nil, artworkURL: artworkURL, artworkData: artworkData)
        }
        let paused = object["paused"] as? Bool ?? true
        let duration = (object["duration"] as? NSNumber)?.doubleValue ?? 0
        let nonEmpty = { (key: String) -> String? in
            (object[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        let nowPlaying = NowPlaying(
            bundleIdentifier: "\(browser).app.\(MediaSource.youtubeMusicWebAppID)",
            parentBundleIdentifier: browser,
            title: title,
            artist: nonEmpty("artist"),
            album: nonEmpty("album"),
            duration: duration > 0 ? duration : nil,
            elapsedTime: (object["time"] as? NSNumber)?.doubleValue ?? 0,
            timestamp: capturedAt,
            playbackRate: paused ? 0 : 1,
            isPlaying: !paused
        )
        return Reading(nowPlaying: nowPlaying, artworkURL: artworkURL, artworkData: artworkData)
    }

    /// `data:image/jpeg;base64,…` → the bytes.
    static func decodeDataURL(_ string: String) -> Data? {
        guard string.hasPrefix("data:"), let comma = string.firstIndex(of: ",") else { return nil }
        return Data(base64Encoded: String(string[string.index(after: comma)...]))
    }

    /// The AppleScript for one scan of one browser: every tab's URL in a
    /// single Apple Event, then the page script in the YouTube Music tab if
    /// there is one. The reply is `<Y|N><M|N>` (a YouTube tab exists, a music
    /// tab exists) followed by the page's JSON.
    static func scanAppleScript(browser: String, pageScript: String) -> String {
        """
        tell application id "\(browser)"
          set allURLs to URL of every tab of every window
          set hasYouTube to "N"
          set musicWindow to 0
          set musicTab to 0
          repeat with wi from 1 to count of allURLs
            set urls to item wi of allURLs
            repeat with ti from 1 to count of urls
              set u to item ti of urls
              if u starts with "https://music.youtube.com" then
                if musicWindow is 0 then
                  set musicWindow to wi
                  set musicTab to ti
                end if
              else if u contains "youtube.com/watch" or u contains "youtube.com/shorts" or u contains "youtube.com/live" then
                set hasYouTube to "Y"
              end if
            end repeat
          end repeat
          if musicWindow is 0 then return hasYouTube & "N"
          return hasYouTube & "M" & (execute tab musicTab of window musicWindow javascript "\(escaped(pageScript))")
        end tell
        """
    }

    /// Runs a command in the first YouTube Music tab.
    static func commandAppleScript(browser: String, pageScript: String) -> String {
        """
        tell application id "\(browser)"
          repeat with w in windows
            repeat with t in tabs of w
              if URL of t starts with "https://music.youtube.com" then
                return execute t javascript "\(escaped(pageScript))"
              end if
            end repeat
          end repeat
          return "none"
        end tell
        """
    }

    /// For an AppleScript string literal.
    static func escaped(_ script: String) -> String {
        script.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    struct Reply: Equatable, Sendable {
        let hasYouTubeTab: Bool
        let hasMusicTab: Bool
        let json: String
    }

    /// Splits a scan reply into its flags and the page's JSON.
    static func splitReply(_ reply: String) -> Reply? {
        guard reply.count >= 2 else { return nil }
        let flags = Array(reply.prefix(2))
        return Reply(hasYouTubeTab: flags[0] == "Y", hasMusicTab: flags[1] == "M", json: String(reply.dropFirst(2)))
    }
}
