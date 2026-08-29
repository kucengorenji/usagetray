import AppKit
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem?
    let shelfManager = ShelfManager()
    private var shakeDetectorStarted = false
    private var clickOutsideMonitors: [Any] = []
    /// Where the in-flight mouse press started, so a press-and-drag can be
    /// told apart from a plain click — see `startClickOutsideMonitor`.
    private var pendingClickOrigin: NSPoint?
    private var settingsWindow: NSWindow?
    private var permissionPollTimer: Timer?
    /// Held so it stays alive alongside the status item's button.
    private var menuBarDropView: DropTargetView?
    /// Permissions already alerted about since launch — one alert each, at
    /// most, per run.
    private var promptedPermissions: Set<ShakePermission> = []
    /// What was granted last time we looked, so a permission going away can
    /// be told apart from one that was never given.
    private var grantedPermissions: Set<ShakePermission> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Set app as accessory (UIElement / Agent App - no Dock icon)
        NSApp.setActivationPolicy(.accessory)

        // Create the one persistent default shelf. Extra shelves (see
        // ShelfManager) are created on demand, only when shake/hotkey needs
        // one and every existing shelf is pinned.
        let defaultShelf = shelfManager.createDefaultShelf()

        // Staged copies outlive the shelves that made them: extra shelves
        // are session-only, so everything they staged is orphaned at quit,
        // and a shelf cleared while a copy was still running leaves one
        // behind too. Nothing else ever goes back for those.
        ShelfStagingService.shared.removeOrphanedStaging(
            keepingItemIDs: Set(defaultShelf.store.items.map(\.id))
        )
        InstantActionsService.removeExpiredArchives()

        // Setup Menu Bar Status Item
        setupStatusBar()

        // Dropover's other two ways to start a shelf: drop onto the menu bar
        // icon, or onto the notch. Neither needs any permission — they're
        // ordinary AppKit drag destinations, not event taps.
        startNotchDropTarget()

        // The hotkey is registered via Carbon RegisterEventHotKey, which
        // needs no special permission, so it can start immediately.
        startHotkey()

        startClickOutsideMonitor()

        // The shake gesture uses a CGEventTap, which needs both Accessibility
        // AND the separate Input Monitoring permission — either missing and
        // the tap still gets created successfully but simply never receives
        // real events, with no error of any kind. Gate it accordingly.
        startShakePermissionFlow()

        Log.app.info("🚀 Dropover Clone Agent initialized!")
    }

    func applicationWillTerminate(_ notification: Notification) {
        // save() queues its write, so quitting right after a drop, rename or
        // delete could take the process away with the write still pending.
        ShelfPersistenceService.shared.flush()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Silent, never prompting: catches the case where the user granted a
        // permission in System Settings and switched straight back.
        applyShakePermissionState()
    }

    // MARK: - Shake permissions

    /// Starts the shake detector if both permissions are already granted;
    /// otherwise alerts about the first missing one (at most once) and waits
    /// for it in the background.
    ///
    /// The alert deliberately doesn't repeat. This used to re-run the whole
    /// check from `applicationDidBecomeActive`, so choosing "Later" meant the
    /// same alert reappeared every single time the app was activated — and
    /// because `NSApp.activate(...)` before `runModal()` itself fires
    /// `applicationDidBecomeActive`, it could even re-enter and stack a
    /// second identical alert before the first one's modal loop had started
    /// (which is what the old re-entrancy guard was patching over). Now the
    /// only repeating part is a silent poll, and the user's route back is
    /// Settings → Permissions.
    private func startShakePermissionFlow() {
        guard !applyShakePermissionState() else { return }
        promptForFirstMissingPermission()
        startPermissionPolling()
    }

    /// Re-reads both permissions and starts the detector once they're both
    /// there. Returns whether the gesture is now good to go. Never prompts.
    @discardableResult
    private func applyShakePermissionState() -> Bool {
        // Seeing a permission granted clears any "Later" the user gave for
        // it, so revoking it later still earns one fresh prompt.
        for permission in ShakePermission.allCases where permission.isTrusted {
            AppPreferences.setPermissionPromptDeclined(false, for: permission)
        }

        let revoked = ShakePermission.allCases.filter { grantedPermissions.contains($0) && !$0.isTrusted }
        grantedPermissions = Set(ShakePermission.allCases.filter(\.isTrusted))
        if !revoked.isEmpty {
            handleRevoked(revoked)
        }

        let missing = ShakePermission.missing
        guard missing.isEmpty else {
            Log.app.warning("⚠️ Shake gesture disabled — missing: \(missing.map(\.displayName).joined(separator: ", "), privacy: .public)")
            return false
        }

        startShakeDetector()
        return true
    }

    /// A permission that was granted and now isn't earns one fresh prompt,
    /// even if it was already prompted for this launch.
    ///
    /// Without this the app goes completely silent after a `tccutil reset` or
    /// a revocation in System Settings. The "at most once per launch" rule
    /// and a persisted "Later" between them mean no alert, no explanation,
    /// and a gesture that just stops working — and the poll that would have
    /// noticed the grant coming back has already stopped itself, because at
    /// the time everything was fine. That combination cost most of a session
    /// to diagnose from the outside.
    private func handleRevoked(_ permissions: [ShakePermission]) {
        for permission in permissions {
            Log.app.warning("\(permission.displayName, privacy: .public) was revoked — asking again.")
            promptedPermissions.remove(permission)
            AppPreferences.setPermissionPromptDeclined(false, for: permission)
        }
        // The tap is inert now; let it be created again when the grant comes
        // back, and start watching for that.
        shakeDetectorStarted = false
        startPermissionPolling()
        promptForFirstMissingPermission()
    }

    private func promptForFirstMissingPermission() {
        guard let permission = ShakePermission.missing.first else { return }
        guard !promptedPermissions.contains(permission) else { return }
        guard !AppPreferences.isPermissionPromptDeclined(permission) else {
            Log.app.info("Skipping \(permission.displayName, privacy: .public) prompt — previously dismissed.")
            return
        }
        promptedPermissions.insert(permission)
        showOnboarding(for: permission)
    }

    /// Watches for the permission being granted in System Settings, without
    /// requiring the user to switch back to this app (which is all
    /// `applicationDidBecomeActive` can offer) and without any further UI.
    /// Stops itself the moment the gesture is live.
    private func startPermissionPolling() {
        guard permissionPollTimer == nil else { return }

        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            guard applyShakePermissionState() else {
                // Still missing something — if the user has just granted the
                // first of the two, ask about the second one now.
                promptForFirstMissingPermission()
                return
            }
            timer.invalidate()
            permissionPollTimer = nil
        }
        // .common so it keeps ticking while a menu is open or a drag is in
        // progress, the same reason the shake detector's run loop source is
        // registered that way.
        RunLoop.main.add(timer, forMode: .common)
        permissionPollTimer = timer
    }

    private func showOnboarding(for permission: ShakePermission) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = permission.onboardingTitle
        alert.informativeText = permission.onboardingMessage
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")

        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else {
            AppPreferences.setPermissionPromptDeclined(true, for: permission)
            Log.app.info("\(permission.displayName, privacy: .public) prompt dismissed — Settings → Permissions can still grant it.")
            return
        }

        // requestPrompt() first: it's what registers the app in the TCC list,
        // so System Settings has a row to switch on. Opening System Settings
        // as well is a fallback for when that prompt doesn't appear (the app
        // is already listed, just switched off) — deferred so the two don't
        // stack on top of each other in the common case.
        permission.requestPrompt()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            guard !permission.isTrusted else { return }
            permission.openSystemSettings()
        }
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem?.button else { return }

        button.image = NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: "Dropover Clone")
        button.action = #selector(statusBarButtonClicked)
        button.target = self
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        // Drag destination laid over the button. Deliberately doesn't
        // override any mouse handling: NSView's default forwards mouseDown
        // to its next responder, which is the button itself, so left/right
        // clicks keep reaching `statusBarButtonClicked` exactly as before.
        let dropView = DropTargetView(frame: button.bounds)
        dropView.autoresizingMask = [.width, .height]
        dropView.isEnabled = { AppPreferences.dropToMenuBarEnabled }
        dropView.onHighlightChange = { [weak button] highlighted in
            button?.highlight(highlighted)
        }
        dropView.onDrop = { [weak self] items in
            guard let self, let frame = statusItem?.button?.window?.frame else { return }
            presentDroppedItems(items, at: NSPoint(x: frame.midX, y: frame.minY))
        }
        button.addSubview(dropView)
        menuBarDropView = dropView
    }

    private func startNotchDropTarget() {
        NotchDropTarget.shared.onDrop = { [weak self] items, anchor in
            self?.presentDroppedItems(items, at: anchor)
        }
        NotchDropTarget.shared.start()
    }

    /// Both non-shelf drop targets end here: the items land on the shelf you
    /// already have, and a shelf is created only when there isn't one to add
    /// to.
    ///
    /// These used to call `createShelf()` unconditionally, on the reasoning
    /// that dropping onto the menu bar or the notch is an explicit "collect
    /// this somewhere new". In use that's wrong: it means every single drop
    /// starts another shelf, so adding three files one at a time leaves them
    /// on three different shelves that then have to be hunted down. Reusing
    /// matches what shake already does, and pinning stays the deliberate way
    /// to say "keep this one, start me a new shelf" — which is the whole
    /// point of pinning existing.
    private func presentDroppedItems(_ items: [ShelfItem], at anchor: NSPoint) {
        let shelf = shelfManager.shelfForDrop()
        for item in items {
            shelf.store.add(item)
        }
        shelfManager.markActive(shelf)

        // A shelf that's already on screen stays where the user put it —
        // yanking it under the menu bar just because that's where the drop
        // landed would move it out from under them mid-workflow.
        if shelf.panel.isVisible {
            shelf.panel.orderFrontRegardless()
        } else {
            shelf.panel.show(near: anchor, placement: .below)
        }
    }

    private func startHotkey() {
        GlobalHotkeyManager.shared.onHotkeyTriggered = { [weak self] in
            self?.toggleShelf()
        }
        GlobalHotkeyManager.shared.startMonitoring()
        if GlobalHotkeyManager.shared.isRegistered {
            Log.app.info("✅ Hotkey active (\(HotkeyDescription.current, privacy: .public)).")
        } else {
            Log.app.warning("⚠️ Hotkey \(HotkeyDescription.current, privacy: .public) could not be registered — another app already claims it.")
        }
    }

    private func startShakeDetector() {
        guard !shakeDetectorStarted else { return }
        shakeDetectorStarted = true

        // The second route: hold a modifier while dragging. Same tap, same
        // permissions, no gesture recognition — so it keeps working when the
        // recognizer doesn't, which is the whole reason it earns its place.
        CursorShakeDetector.shared.onModifierTriggered = { [weak self] in
            Log.shake.info("⌃ Modifier-drag trigger — showing shelf.")
            self?.shelfManager.summonShelf().panel.showNearMouse()
        }
        CursorShakeDetector.shared.applyModifierKey(AppPreferences.modifierTriggerKey)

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
            self?.hideShelvesAfterDragOut()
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

    /// Dropover's Tip #10: after dragging items out, the shelf gets out of
    /// the way — unless Shift was held, which keeps it around for dropping
    /// the same items somewhere else too. `ShelfView` flags the shelf when
    /// the drag starts; the hiding waits until the mouse comes back up,
    /// because ordering the panel out mid-drag would cancel the very drag
    /// session it was started for.
    private func hideShelvesAfterDragOut() {
        // A drag that asked to move takes its items off the shelf now that
        // the drag session is over and the destination has had them.
        for shelf in shelfManager.shelves where !shelf.itemsToRemoveAfterDragOut.isEmpty {
            let moved = shelf.itemsToRemoveAfterDragOut
            shelf.itemsToRemoveAfterDragOut.removeAll()
            for item in shelf.store.items where moved.contains(item.id) {
                shelf.store.remove(item)
            }
        }

        for shelf in shelfManager.shelves where shelf.hidesAfterDragOut {
            shelf.hidesAfterDragOut = false
            guard !shelf.isPinned else { continue }
            shelf.panel?.orderOut(nil)
        }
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
        guard NSApp.currentEvent?.type == .rightMouseUp else {
            toggleShelf()
            return
        }
        statusItem?.menu = makeStatusMenu()
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil // detach again so the next left-click reaches this action
    }

    @objc func toggleShelf() {
        // The shelf last summoned or dropped onto, not `shelves.first`.
        // Targeting the default specifically meant that dropping files onto
        // the menu bar icon (which opens a new shelf) and then clicking that
        // same icon to get them back opened the empty default shelf instead
        // — the drop looked lost. See ShelfManager.activeShelf.
        shelfManager.shelfToReopen?.panel.toggleNearMouse()
    }

    /// Brings one specific shelf back, from the status menu's list.
    @objc func showShelf(_ sender: NSMenuItem) {
        guard let shelf = sender.representedObject as? ManagedShelf else { return }
        shelfManager.markActive(shelf)
        shelf.panel.showNearMouse()
    }

    @objc func clearShelfItems() {
        shelfManager.shelfToReopen?.store.clear()
    }

    /// Manages its own NSWindow rather than relying on SwiftUI's Settings
    /// scene (declared in DropoverCloneApp only to satisfy App's Scene
    /// requirement — it's otherwise unused). Reaching that scene normally
    /// goes through the `showSettingsWindow:` selector, which SwiftUI only
    /// wires up when it builds a full standard app menu — something an
    /// `.accessory` (no Dock icon) app never gets, so that selector finds no
    /// responder here and silently does nothing.
    @objc func openSettings() {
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

    @objc func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
