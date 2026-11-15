import AppKit
import CoreGraphics

/// Wraps the "Input Monitoring" TCC permission (System Settings → Privacy &
/// Security → Input Monitoring) — separate from Accessibility, and what a
/// `CGEventTap` actually needs to receive real events. `CGEvent.tapCreate`
/// can succeed (return a non-nil tap) even without this granted; the tap
/// just never gets called with real data, silently, no error of any kind.
enum InputMonitoringPermission {
    static var isTrusted: Bool {
        CGPreflightListenEventAccess()
    }

    /// Triggers the system "add to Input Monitoring list" prompt if not
    /// already trusted. Returns the trust state at call time (the user
    /// still has to act in System Settings before it flips to true).
    @discardableResult
    static func requestPrompt() -> Bool {
        CGRequestListenEventAccess()
    }

    static func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
