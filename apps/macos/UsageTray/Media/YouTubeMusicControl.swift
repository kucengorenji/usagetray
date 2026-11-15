import AppKit
import ApplicationServices

/// Presses YouTube Music's own buttons, through Accessibility.
///
/// MediaRemote can't aim a command at YouTube Music: it shares a browser
/// process with any YouTube tab, and the browser hands every command to
/// whichever of its media sessions it considers active — measured, a Play
/// aimed at YouTube Music with a fully resolved player path started a paused
/// YouTube video instead (`design.md` §12.4). The web app's window, read
/// through Accessibility, has the player's real buttons; pressing those
/// can't go anywhere else. It uses the Accessibility permission the shake
/// gesture already asks for, and nothing more.
///
/// Found by structure, not by label, so it works in any language:
/// play/pause is the button inside `ytmusicPlayerControlsPlayPauseButton`,
/// previous and next are the first and last buttons in
/// `ytmusicPlayerControlsHost` (the player as of November 2026), with the
/// older `ytmusic-player-bar` ids as a fallback.
enum YouTubeMusicControl {
    enum Button {
        case playPause
        case previous
        case next
    }

    static var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// Whether the press reached a button.
    @discardableResult
    static func press(_ button: Button) -> Bool {
        guard isTrusted else { return false }
        // The tree walk takes a few hundred milliseconds, so the buttons are
        // remembered; a stale one (the page reloaded) fails, and is found
        // again.
        if let cached, perform(button, on: cached) {
            return true
        }
        cached = findControls()
        guard let cached else { return false }
        return perform(button, on: cached)
    }

    private static var cached: Controls?

    private static func perform(_ button: Button, on controls: Controls) -> Bool {
        let target: AXUIElement? = switch button {
        case .playPause: controls.playPause
        case .previous: controls.previous
        case .next: controls.next
        }
        guard let target else { return false }
        return AXUIElementPerformAction(target, kAXPressAction as CFString) == .success
    }

    /// The web app's process: Chromium runs each installed web app as a
    /// shim with its own bundle ID, and the window is reachable through it.
    static var runningApp: NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first {
            guard let bundle = $0.bundleIdentifier else { return false }
            return MediaSource.classify(bundleIdentifier: bundle, hasYouTubeTab: false) == .youtubeMusic
        }
    }

    private struct Controls {
        var playPause: AXUIElement?
        var previous: AXUIElement?
        var next: AXUIElement?
    }

    private static func findControls() -> Controls? {
        guard let app = runningApp else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        enableWebAccessibility(element)
        let windows = (attribute(element, kAXWindowsAttribute) as? [AXUIElement] ?? [])
            .filter { attribute($0, kAXRoleAttribute) as? String == kAXWindowRole }
        for window in windows {
            var controls = Controls()
            search(window, depth: 0, into: &controls)
            if controls.playPause != nil {
                return controls
            }
        }
        return nil
    }

    /// Chromium builds a page's accessibility tree only for an assistive
    /// app that asks for it.
    private static func enableWebAccessibility(_ app: AXUIElement) {
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        if let browser = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first {
            let main = AXUIElementCreateApplication(browser.processIdentifier)
            AXUIElementSetAttributeValue(main, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(main, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }

    private static let maximumDepth = 40

    private static func search(_ element: AXUIElement, depth: Int, into controls: inout Controls) {
        guard depth < maximumDepth, controls.playPause == nil || controls.next == nil else { return }
        let classes = attribute(element, "AXDOMClassList") as? [String] ?? []
        let identifier = attribute(element, "AXDOMIdentifier") as? String ?? ""
        let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []

        if classes.contains("ytmusicPlayerControlsHost") {
            let buttons = children.filter { attribute($0, kAXRoleAttribute) as? String == kAXButtonRole }
            controls.previous = buttons.first
            controls.next = buttons.count > 1 ? buttons.last : nil
        }
        if classes.contains("ytmusicPlayerControlsPlayPauseButton") || identifier == "play-pause-button" {
            controls.playPause = attribute(element, kAXRoleAttribute) as? String == kAXButtonRole
                ? element
                : children.first { attribute($0, kAXRoleAttribute) as? String == kAXButtonRole } ?? element
        }
        if classes.contains("previous-button"), controls.previous == nil { controls.previous = element }
        if classes.contains("next-button"), controls.next == nil { controls.next = element }

        for child in children {
            search(child, depth: depth + 1, into: &controls)
        }
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return value
    }

    /// Whether a browser window is showing YouTube — its title is the
    /// front tab's, "… - YouTube". Only what is on screen, which is the case
    /// that matters: the video someone is watching.
    static func browserShowsYouTube() -> Bool {
        guard isTrusted else { return false }
        for bundle in MediaSource.browsers {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundle) {
                let element = AXUIElementCreateApplication(app.processIdentifier)
                let windows = attribute(element, kAXWindowsAttribute) as? [AXUIElement] ?? []
                if windows.contains(where: { (attribute($0, kAXTitleAttribute) as? String ?? "").contains(" - YouTube") }) {
                    return true
                }
            }
        }
        return false
    }
}
