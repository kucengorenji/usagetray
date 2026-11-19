import Foundation

/// One song in YouTube Music's queue ("Up next").
nonisolated struct QueueItem: Equatable, Identifiable, Sendable, Decodable {
    /// Its place in the queue: the same song can be in it twice.
    let index: Int
    let title: String
    let artist: String
    let duration: String
    let thumbnail: URL?
    /// The song playing now.
    let isCurrent: Bool

    var id: Int {
        index
    }

    private enum CodingKeys: String, CodingKey {
        case index = "i", title = "t", artist = "a", duration = "d", thumbnail = "u", isCurrent = "c"
    }

    init(index: Int, title: String, artist: String, duration: String, thumbnail: URL?, isCurrent: Bool) {
        self.index = index
        self.title = title
        self.artist = artist
        self.duration = duration
        self.thumbnail = thumbnail
        self.isCurrent = isCurrent
    }

    /// The same song with another picture.
    func with(thumbnail: URL?) -> QueueItem {
        QueueItem(index: index, title: title, artist: artist, duration: duration, thumbnail: thumbnail, isCurrent: isCurrent)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        index = try container.decode(Int.self, forKey: .index)
        title = try container.decode(String.self, forKey: .title)
        artist = try container.decodeIfPresent(String.self, forKey: .artist) ?? ""
        duration = try container.decodeIfPresent(String.self, forKey: .duration) ?? ""
        thumbnail = try container.decodeIfPresent(String.self, forKey: .thumbnail).flatMap(URL.init(string:))
        isCurrent = try container.decodeIfPresent(Bool.self, forKey: .isCurrent) ?? false
    }
}

/// Reads YouTube Music's queue from the web app's page, and plays a song
/// from it.
///
/// Accessibility can't: the page builds the queue into its accessibility
/// tree only while the full player page is open, not under the mini player.
/// The page itself always has it, so this asks the browser to run a line
/// of JavaScript in the YouTube Music window, through AppleScript. Chrome
/// allows that only once "Allow JavaScript from Apple Events" (View →
/// Developer) is on, and macOS asks once whether UsageTray may control the
/// browser (`design.md` §12.5).
nonisolated enum YouTubeMusicQueue {
    enum Failure: Error, Equatable {
        /// The browser's "Allow JavaScript from Apple Events" is off.
        case javaScriptOff
        /// macOS hasn't let UsageTray control the browser.
        case notAllowed
        /// No YouTube Music window, or its page has no queue.
        case unavailable
    }

    /// What a read found.
    enum Read: Equatable {
        /// The queue is as it was when it hashed to the hash asked about.
        case unchanged
        case changed([QueueItem], hash: String)
    }

    /// The song list, as JSON, after its hash and a line break: every item
    /// of the page's queue, the automix ones after the chosen ones, as the
    /// page lays them out. Just `=` when the hash is `__KNOWN__`, so an
    /// unchanged queue of 70-odd songs isn't sent and decoded every few
    /// seconds. A picture the page hasn't loaded yet is a 1×1 `data:` GIF
    /// (it loads them as they scroll into view): that is no picture.
    private static let readScript = """
    (() => {
      const items = [...(document.querySelector('ytmusic-player-queue')?.querySelectorAll('ytmusic-player-queue-item') ?? [])];
      const text = (item, selector) => (item.querySelector(selector)?.textContent ?? '').replace(/\\s+/g, ' ').trim();
      const json = JSON.stringify(items.map((item, i) => {
        const src = item.querySelector('img')?.src ?? '';
        return {
          i,
          t: item.querySelector('.song-title')?.getAttribute('title') || text(item, '.song-title'),
          a: item.querySelector('.byline')?.getAttribute('title') || text(item, '.byline'),
          d: text(item, '.duration'),
          u: src.startsWith('http') ? src : null,
          c: item.hasAttribute('selected') || ['playing', 'paused'].includes(item.getAttribute('play-button-state'))
        };
      }));
      let h = 5381;
      for (let i = 0; i < json.length; i++) h = ((h * 33) ^ json.charCodeAt(i)) >>> 0;
      return String(h) === '__KNOWN__' ? '=' : h + '\\n' + json;
    })()
    """

    /// The songs in the queue of the YouTube Music window in the browser
    /// `browser` (a bundle ID), or `.unchanged` when they still hash to
    /// `known`. Takes a moment; not on the main actor.
    static func read(browser: String, known: String? = nil) -> Result<Read, Failure> {
        // Only ever digits: it is spliced into the script.
        let known = known.flatMap { $0.allSatisfy(\.isNumber) ? $0 : nil } ?? ""
        switch run(readScript.replacingOccurrences(of: "__KNOWN__", with: known), in: browser) {
        case let .success(output):
            return parse(output).map(Result.success) ?? .failure(.unavailable)
        case let .failure(failure):
            return .failure(failure)
        }
    }

    /// The script's answer: `=`, or the hash, a line break and the JSON.
    static func parse(_ output: String) -> Read? {
        if output == "=" { return .unchanged }
        guard let newline = output.firstIndex(of: "\n") else { return nil }
        let hash = String(output[..<newline])
        guard !hash.isEmpty, hash.allSatisfy(\.isNumber),
              let items = try? JSONDecoder().decode([QueueItem].self, from: Data(output[output.index(after: newline)...].utf8))
        else { return nil }
        return .changed(items, hash: hash)
    }

    /// Long enough for a busy browser; a read that takes longer is dropped
    /// rather than holding up the next one.
    static let timeout: TimeInterval = 2

    /// Plays the song at `index` in the queue, the way a click on it does.
    @discardableResult
    static func play(index: Int, browser: String) -> Bool {
        let script = """
        (() => {
          const item = [...(document.querySelector('ytmusic-player-queue')?.querySelectorAll('ytmusic-player-queue-item') ?? [])][\(index)];
          if (!item) return 'none';
          (item.querySelector('ytmusic-play-button-renderer') ?? item.querySelector('.song-info') ?? item).click();
          return 'ok';
        })()
        """
        return (try? run(script, in: browser).get()) == "ok"
    }

    /// The browser's own bundle ID for a web app's: Chromium names an
    /// installed web app `<browser>.app.<id>`.
    static func browser(ofWebApp bundleIdentifier: String) -> String? {
        guard let range = bundleIdentifier.range(of: ".app.") else { return nil }
        let browser = String(bundleIdentifier[..<range.lowerBound])
        // Only ever spliced into the script as a bundle ID.
        guard !browser.isEmpty, browser.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else { return nil }
        return browser
    }

    /// Runs `javaScript` in the browser's YouTube Music window and returns
    /// what it returns. Through `osascript`, which can run off the main
    /// thread where `NSAppleScript` can't; macOS still asks on UsageTray's
    /// behalf, as the app responsible for it.
    private static func run(_ javaScript: String, in browser: String) -> Result<String, Failure> {
        let appleScript = """
        on run argv
          tell application id "\(browser)"
            repeat with theWindow in windows
              set theTab to active tab of theWindow
              if URL of theTab starts with "https://music.youtube.com" then
                return execute theTab javascript (item 1 of argv)
              end if
            end repeat
          end tell
          return "__none__"
        end run
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", appleScript, javaScript]
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            return .failure(.unavailable)
        }
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: deadline)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let message = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        process.waitUntilExit()
        deadline.cancel()
        guard process.terminationReason == .exit else { return .failure(.unavailable) }
        guard process.terminationStatus == 0 else {
            // Chrome's error for the switched-off setting is number 12; macOS
            // refusing the Apple event is -1743.
            if message.contains("(12)") || message.contains("JavaScript through AppleScript is turned off") {
                return .failure(.javaScriptOff)
            }
            if message.contains("-1743") || message.contains("-1744") {
                return .failure(.notAllowed)
            }
            return .failure(.unavailable)
        }
        let result = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return result == "__none__" || result.isEmpty ? .failure(.unavailable) : .success(result)
    }
}
