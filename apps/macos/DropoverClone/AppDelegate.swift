import SwiftUI
import AppKit

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem?
    var floatingPanel: FloatingPanel<ShelfView>?
    var statusBarMenu: NSMenu?
    let shelfStore = ShelfStore()
    private var shakeDetectorStarted = false
    private var localClickOutsideMonitor: Any?
    private var globalClickOutsideMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Set app as accessory (UIElement / Agent App - no Dock icon)
        NSApp.setActivationPolicy(.accessory)

        // Initialize Floating Shelf Panel
        setupFloatingPanel()

        // Setup Menu Bar Status Item
        setupStatusBar()

        // The hotkey is registered via Carbon RegisterEventHotKey, which
        // needs no special permission, so it can start immediately.
        startHotkey()

        startClickOutsideMonitor()

        // The shake gesture uses NSEvent's global mouse monitors, which
        // register successfully but simply never fire without Accessibility
        // permission — with no error of any kind. Gate it accordingly.
        checkAccessibilityPermission()

        Log.app.info("🚀 Dropover Clone Agent initialized!")
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Catches the case where the user granted permission in System
        // Settings and switched back to this app afterwards.
        if !shakeDetectorStarted && AccessibilityPermission.isTrusted {
            startShakeDetector()
        }
    }

    private func checkAccessibilityPermission() {
        if AccessibilityPermission.isTrusted {
            startShakeDetector()
        } else {
            Log.app.warning("⚠️ Accessibility permission not granted — shake gesture disabled.")
            showAccessibilityOnboarding()
        }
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

    private func setupFloatingPanel() {
        let shelfView = ShelfView(
            store: shelfStore,
            onClose: { [weak self] in
                self?.floatingPanel?.orderOut(nil)
            }
        )

        floatingPanel = FloatingPanel(contentView: shelfView)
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
        menu.addItem(NSMenuItem(title: "Dropover Clone v1.0", action: nil, keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Show/Hide Shelf (Opt + Space)", action: #selector(toggleShelf), keyEquivalent: " "))
        menu.addItem(NSMenuItem(title: "Clear Shelf Items", action: #selector(clearShelfItems), keyEquivalent: ""))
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
            self?.floatingPanel?.showNearMouse()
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
    private func startClickOutsideMonitor() {
        let handleClick: (NSEvent) -> Void = { [weak self] _ in
            self?.dismissPanelIfClickedOutside()
        }
        localClickOutsideMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            handleClick(event)
            return event
        }
        globalClickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: handleClick)
    }

    private func dismissPanelIfClickedOutside() {
        guard let panel = floatingPanel, panel.isVisible else { return }

        let location = NSEvent.mouseLocation
        if panel.frame.contains(location) { return }
        // Don't fight the status item's own click handling — otherwise a
        // click on it while the shelf is open would close-then-reopen
        // instead of the plain toggle the user expects.
        if let statusButtonWindow = statusItem?.button?.window, statusButtonWindow.frame.contains(location) { return }

        panel.orderOut(nil)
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
        floatingPanel?.toggleNearMouse()
    }

    @objc private func clearShelfItems() {
        shelfStore.clear()
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
