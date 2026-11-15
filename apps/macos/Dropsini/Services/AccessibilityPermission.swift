import AppKit
import ApplicationServices

/// Wraps the Accessibility (TCC) trust check that global event monitors
/// silently depend on. Without it, `NSEvent.addGlobalMonitorForEvents` just
/// never fires — no error, no crash, the hotkey and shake gesture simply do
/// nothing on a clean machine.
enum AccessibilityPermission {
    static var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// Triggers the system "add to Accessibility list" prompt if not already
    /// trusted. Returns the trust state at call time (the user still has to
    /// act in System Settings before it flips to true).
    @discardableResult
    static func requestPrompt() -> Bool {
        // The literal value of `kAXTrustedCheckOptionPrompt`, which is imported
        // as a mutable global and so can't be read under strict concurrency.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
