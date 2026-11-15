import AppKit
import SwiftUI

/// Holds the diagnostics window so it isn't rebuilt (or deallocated) each
/// time it's opened — the same reason `AppDelegate` manages the Settings
/// window itself rather than going through SwiftUI's Settings scene.
final class ShakeDiagnosticsWindow {
    static let shared = ShakeDiagnosticsWindow()

    private var window: NSWindow?

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: ShakeDiagnosticsView())
            let window = NSWindow(contentViewController: hosting)
            window.title = "Shake Diagnostics"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
