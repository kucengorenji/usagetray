import AppKit
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem?
    var statusBarMenu: NSMenu?
    let shelfManager = ShelfManager()
    private var shakeDetectorStarted = false
    private var clickOutsideMonitors: [Any] = []
    /// Where the in-flight mouse press started, so a press-and-drag can be
    /// told apart from a plain click — see `startClickOutsideMonitor`.
    private var pendingClickOrigin: NSPoint?
    private var settingsWindow: NSWindow?
    private var isCheckingShakePermissions = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Set app as accessory (UIElement / Agent App - no Dock icon)
        NSApp.setActivationPolicy(.accessory)

        // Create the one persistent default shelf. Extra shelves (see
        // ShelfManager) are created on demand, only when shake/hotkey needs
        // one and every existing shelf is pinned.
        shelfManager.createDefaultShelf()

        // Setup Menu Bar Status Item
        setupStatusBar()

        // The hotkey is registered via Carbon RegisterEventHotKey, which
        // needs no special permission, so it can start immediately.
        startHotkey()

        startClickOutsideMonitor()

        // The shake gesture uses a CGEventTap, which needs both Accessibility
        // AND the separate Input Monitoring permission — either missing and
        // the tap still gets created successfully but simply never receives
        // real events, with no error of any kind. Gate it accordingly.
        checkShakePermissions()

        Log.app.info("🚀 Dropover Clone Agent initialized!")
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Catches the case where the user granted a permission in System
        // Settings and switched back to this app afterwards — from either
        // pane, since checkShakePermissions() re-checks both in order.
        if !shakeDetectorStarted {
            checkShakePermissions()
        }
    }

    /// Guarded against re-entrancy: `showAccessibilityOnboarding`/
    /// `showInputMonitoringOnboarding` call `NSApp.activate(...)` before
    /// `runModal()`, which fires `applicationDidBecomeActive` — and since
    /// that also calls this method, without the guard it would re-enter
    /// here (permission still not granted, `shakeDetectorStarted` still
    /// false) and show the *same* alert a second time, back to back,
    /// before the first one's modal loop even starts.
    private func checkShakePermissions() {
        guard !isCheckingShakePermissions else { return }
        isCheckingShakePermissions = true
        defer { isCheckingShakePermissions = false }

        guard AccessibilityPermission.isTrusted else {
            Log.app.warning("⚠️ Accessibility permission not granted — shake gesture disabled.")
            showAccessibilityOnboarding()
            return
        }
        guard InputMonitoringPermission.isTrusted else {
            Log.app.warning("⚠️ Input Monitoring permission not granted — shake gesture disabled.")
            showInputMonitoringOnboarding()
            return
        }
        startShakeDetector()
    }

    private func showAccessibilityOnboarding() {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Accessibility Access Needed"
        alert.informativeText = "Dropover Clone listens for the shake gesture and the Opt+Space hotkey in the background, which macOS only allows once Accessibility access is granted.\n\nGrant it in System Settings, then switch back to this app."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            AccessibilityPermission.requestPrompt()
            AccessibilityPermission.openSystemSettings()
        }
    }

    /// Separate from Accessibility — macOS requires this specifically for a
    /// CGEventTap to actually receive events (the shake detector's
    /// mechanism). Shown only after Accessibility is already granted, so the
    /// two prompts don't compete for the user's attention at once.
    private func showInputMonitoringOnboarding() {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Input Monitoring Access Needed"
        alert.informativeText = "The shake gesture also needs Input Monitoring access — a separate permission from Accessibility — to actually detect mouse movement in the background.\n\nGrant it in System Settings, then switch back to this app."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            InputMonitoringPermission.requestPrompt()
            InputMonitoringPermission.openSystemSettings()
        }
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem?.button {
            button.image = NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: "Dropover Clone")
            button.action = #selector(statusBarButtonClicked)
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Dropover Clone v0.9", action: nil, keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Show/Hide Shelf (Opt + Space)", action: #selector(toggleShelf), keyEquivalent: " "))
        menu.addItem(NSMenuItem(title: "Clear Shelf Items", action: #selector(clearShelfItems), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Quit Dropover Clone", action: #selector(quitApp), keyEquivalent: "q"))

        // Deliberately NOT assigned to statusItem.menu: doing so makes AppKit
        // show the menu on every click and swallow `button.action`, so a
        // plain left-click could never reach `statusBarButtonClicked`.
        // Instead we show it ourselves, only on right-click.
        statusBarMenu = menu
    }

    private func startHotkey() {
        GlobalHotkeyManager.shared.onHotkeyTriggered = { [weak self] in
            self?.toggleShelf()
        }
        GlobalHotkeyManager.shared.startMonitoring()
        Log.app.info("✅ Hotkey active (Opt+Space).")
    }

    private func startShakeDetector() {
        guard !shakeDetectorStarted else { return }
        shakeDetectorStarted = true

        CursorShakeDetector.shared.onShakeDetected = { [weak self] in
            Log.shake.info("👋 Mouse Shake Detected -> Showing Shelf!")
            // Reuses the current shelf, unless it's pinned — in which case
            // this spins up a brand-new one instead of fighting over it.
            self?.shelfManager.summonShelf().panel.showNearMouse()
        }
        CursorShakeDetector.shared.startMonitoring()
        Log.app.info("✅ Shake detector active.")
    }

    /// Dismisses the shelf when the user clicks anywhere outside it — a
    /// nonactivating panel doesn't get that for free the way a normal window
    /// closing on resignation would. A local monitor covers clicks inside
    /// our own app's other windows (no permission needed); catching a click
    /// in another app requires a global monitor, which — like the shake
    /// detector — only fires once Accessibility is granted. Both are safe
    /// to install unconditionally; the global one is simply inert until then.
    ///
    /// Deliberately acts on mouse *up*, and only when the pointer barely
    /// moved since mouse down. Dismissing on mouse down instead (the
    /// previous behaviour) closed the shelf at the very start of every drag
    /// that originated anywhere else — which is every drag from Finder, i.e.
    /// exactly the gesture the shelf exists to receive. The shelf vanished
    /// before it could ever become a drop target. Waiting for a stationary
    /// mouse up keeps "click elsewhere to dismiss" working while leaving
    /// press-and-drag alone.
    private func startClickOutsideMonitor() {
        let mouseDownMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        let mouseUpMask: NSEvent.EventTypeMask = [.leftMouseUp, .rightMouseUp]

        let handleMouseDown: (NSEvent) -> Void = { [weak self] _ in
            self?.pendingClickOrigin = NSEvent.mouseLocation
        }
        let handleMouseUp: (NSEvent) -> Void = { [weak self] _ in
            self?.dismissPanelIfClickedOutside(endingAt: NSEvent.mouseLocation)
        }

        clickOutsideMonitors = [
            NSEvent.addLocalMonitorForEvents(matching: mouseDownMask) { event in
                handleMouseDown(event)
                return event
            },
            NSEvent.addLocalMonitorForEvents(matching: mouseUpMask) { event in
                handleMouseUp(event)
                return event
            },
            NSEvent.addGlobalMonitorForEvents(matching: mouseDownMask, handler: handleMouseDown),
            NSEvent.addGlobalMonitorForEvents(matching: mouseUpMask, handler: handleMouseUp)
        ].compactMap { $0 }
    }

    /// How far the pointer may travel between mouse down and mouse up and
    /// still count as a click rather than a drag.
    private static let clickSlop: CGFloat = 5

    private func dismissPanelIfClickedOutside(endingAt location: NSPoint) {
        let origin = pendingClickOrigin
        pendingClickOrigin = nil

        // No recorded press (the press happened before we started watching,
        // or belonged to another session) — treat it as a drag and leave the
        // shelf alone rather than guessing.
        guard let origin else { return }
        let travel = hypot(location.x - origin.x, location.y - origin.y)
        guard travel <= Self.clickSlop else { return }

        // Don't fight the status item's own click handling — otherwise a
        // click on it while a shelf is open would close-then-reopen instead
        // of the plain toggle the user expects.
        if let statusButtonWindow = statusItem?.button?.window, statusButtonWindow.frame.contains(location) { return }

        for shelf in shelfManager.shelves {
            // Pinned shelves are meant to stay open through exactly this
            // kind of incidental interaction elsewhere.
            guard !shelf.isPinned, let panel = shelf.panel, panel.isVisible else { continue }
            guard !panel.frame.contains(location) && !panel.frame.contains(origin) else { continue }
            panel.orderOut(nil)
        }
    }

    @objc private func statusBarButtonClicked() {
        guard NSApp.currentEvent?.type == .rightMouseUp, let menu = statusBarMenu else {
            toggleShelf()
            return
        }
        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil // detach again so the next left-click reaches this action
    }

    @objc private func toggleShelf() {
        // The hotkey and menu bar item always target the default shelf
        // specifically — a predictable destination regardless of how many
        // extra shelves shake has spun up.
        shelfManager.defaultShelf?.panel.toggleNearMouse()
    }

    @objc private func clearShelfItems() {
        shelfManager.defaultShelf?.store.clear()
    }

    /// Manages its own NSWindow rather than relying on SwiftUI's Settings
    /// scene (declared in DropoverCloneApp only to satisfy App's Scene
    /// requirement — it's otherwise unused). Reaching that scene normally
    /// goes through the `showSettingsWindow:` selector, which SwiftUI only
    /// wires up when it builds a full standard app menu — something an
    /// `.accessory` (no Dock icon) app never gets, so that selector finds no
    /// responder here and silently does nothing.
    @objc private func openSettings() {
        if settingsWindow == nil {
            let hosting = NSHostingController(rootView: SettingsView())
            let window = NSWindow(contentViewController: hosting)
            window.title = "Dropover Clone Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false // reused on next open, not recreated
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
