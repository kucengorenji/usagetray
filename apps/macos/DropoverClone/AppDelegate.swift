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
    /// Owns everything about whether the shake gesture has the permissions it
    /// needs — asking, remembering a "Later", noticing a revocation, polling.
    private let shakePermissions = ShakePermissionCoordinator()
    /// Drives docked shelves pulling in and sliding back out.
    private var dockRetractionTimer: Timer?
    /// Held so it stays alive alongside the status item's button.
    private var menuBarDropView: DropTargetView?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Registers this app as the handler for the Services menu entry
        // declared in Info.plist.
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()

        // Set app as accessory (UIElement / Agent App - no Dock icon)
        NSApp.setActivationPolicy(.accessory)

        // Create the one persistent default shelf. Extra shelves (see
        // ShelfManager) are created on demand, only when shake/hotkey needs
        // one and every existing shelf is pinned.
        // Everything that was open at quit comes back; if there was nothing,
        // start with the one empty shelf the app has always had.
        if !shelfManager.restoreShelves() {
            shelfManager.createDefaultShelf()
        }
        let defaultShelf = shelfManager.defaultShelf ?? shelfManager.createDefaultShelf()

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
        startDockRetractionTimer()

        // The shake gesture uses a CGEventTap, which needs both Accessibility
        // AND the separate Input Monitoring permission — either missing and
        // the tap still gets created successfully but simply never receives
        // real events, with no error of any kind. Gate it accordingly.
        startShakePermissionFlow()

        Log.app.info("🚀 Dropover Clone Agent initialized!")
    }

    // MARK: - Reached from outside the app

    /// Used by the Shortcuts actions, which deliberately don't decide for
    /// themselves which shelf to use — that rule already has one answer.
    func addItemsFromIntent(_ items: [ShelfItem]) {
        let shelf = shelfManager.shelfForDrop()
        for item in items {
            shelf.store.add(item)
        }
        shelfManager.markActive(shelf)
        shelf.panel.show(anchor: NSEvent.mouseLocation, contextual: .beside)
    }

    /// The files on the shelf last used, for the "get files" action.
    func currentShelfFileURLs() -> [URL] {
        (shelfManager.shelfToReopen?.store.items ?? []).compactMap(\.resolvedURL)
    }

    /// The Services menu entry: "Add to Dropover Clone", available anywhere
    /// a file or a piece of text can be selected.
    @objc func addToShelf(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        ShelfDropLoader.loadItems(from: pasteboard) { [weak self] items in
            guard let self, !items.isEmpty else { return }
            let shelf = shelfManager.shelfForDrop()
            for item in items {
                shelf.store.add(item)
            }
            shelfManager.markActive(shelf)
            shelf.panel.show(anchor: NSEvent.mouseLocation, contextual: .beside)
        }
    }

    /// `dropoverclone://` URLs, so a script or a launcher can open a shelf.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            switch ExternalRequest.Action.from(url) {
            case .clipboard:
                newShelfFromClipboard()
            case .shelf:
                showSummonedShelf()
            case .reopen:
                reopenLastClosedShelf()
            case nil:
                Log.app.warning("Unrecognised URL: \(url.absoluteString, privacy: .public)")
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // save() queues its write, so quitting right after a drop, rename or
        // delete could take the process away with the write still pending.
        shelfManager.saveAll()
        ShelfPersistenceService.shared.flush()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Silent, never prompting: catches the case where the user granted a
        // permission in System Settings and switched straight back.
        shakePermissions.refresh()
    }

    /// The shake gesture is a CGEventTap, which needs both Accessibility AND
    /// the separate Input Monitoring permission — either missing and the tap
    /// is still created successfully but simply never receives real events,
    /// with no error of any kind. So it is started and stopped by whether
    /// those grants are in place.
    private func startShakePermissionFlow() {
        shakePermissions.onReadinessChanged = { [weak self] ready in
            guard let self else { return }
            if ready {
                startShakeDetector()
            } else {
                shakeDetectorStarted = false
                CursorShakeDetector.shared.stopMonitoring()
            }
        }
        shakePermissions.start()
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
    /// Every summon route ends here, so they can't drift apart about where a
    /// shelf appears — the same reasoning as `ShelfManager.shelfToReopen` for
    /// *which* shelf.
    private func showSummonedShelf() {
        let shelf = shelfManager.summonShelf()
        shelf.panel.show(anchor: NSEvent.mouseLocation, contextual: .beside)
    }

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
            // `.below` is the contextual choice — hanging off whatever was
            // dropped on. A fixed position overrides it.
            shelf.panel.show(anchor: anchor, contextual: .below)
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
            self?.showSummonedShelf()
        }
        CursorShakeDetector.shared.applyModifierKey(AppPreferences.modifierTriggerKey)

        CursorShakeDetector.shared.onShakeDetected = { [weak self] in
            Log.shake.info("👋 Mouse Shake Detected -> Showing Shelf!")
            // Reuses the current shelf, unless it's pinned — in which case
            // this spins up a brand-new one instead of fighting over it.
            self?.showSummonedShelf()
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
    /// Any shelf that was just dragged snaps to an edge if it was let go
    /// close enough to one.
    private func snapDraggedShelves() {
        for shelf in shelfManager.shelves where shelf.panel?.isVisible ?? false {
            shelfManager.snapIfNearEdge(shelf)
        }
    }

    /// Docked shelves pull themselves in when the pointer leaves, and slide
    /// back out when it returns to their strip.
    ///
    /// Polled rather than driven by mouse-moved events: a global mouse-moved
    /// monitor needs Accessibility, and docking has no business being one
    /// more thing that stops working when a permission lapses.
    private func startDockRetractionTimer() {
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard shelfManager.shelves.contains(where: { $0.dockedEdge != nil }) else { return }
            shelfManager.updateRetraction(pointer: NSEvent.mouseLocation)
        }
        RunLoop.main.add(timer, forMode: .common)
        dockRetractionTimer = timer
    }

    private func startClickOutsideMonitor() {
        let mouseDownMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        let mouseUpMask: NSEvent.EventTypeMask = [.leftMouseUp, .rightMouseUp]

        let handleMouseDown: (NSEvent) -> Void = { [weak self] _ in
            self?.pendingClickOrigin = NSEvent.mouseLocation
        }
        let handleMouseUp: (NSEvent) -> Void = { [weak self] _ in
            self?.hideShelvesAfterDragOut()
            self?.dismissPanelIfClickedOutside(endingAt: NSEvent.mouseLocation)
            // A shelf let go near an edge parks itself there.
            self?.snapDraggedShelves()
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

    /// Brings back what was on the last shelf that was closed.
    @objc func reopenLastClosedShelf() {
        guard let shelf = shelfManager.reopenLastClosed() else { return }
        shelf.panel.show(anchor: NSEvent.mouseLocation, contextual: .beside)
    }

    @objc func closeAllShelves() {
        shelfManager.closeAll()
    }

    /// A shelf holding whatever is on the clipboard right now.
    @objc func newShelfFromClipboard() {
        ShelfDropLoader.loadItems(from: NSPasteboard.general) { [weak self] items in
            guard let self, !items.isEmpty else {
                NSSound.beep()
                return
            }
            let shelf = shelfManager.createShelf()
            for item in items {
                shelf.store.add(item)
            }
            shelfManager.markActive(shelf)
            shelf.panel.show(anchor: NSEvent.mouseLocation, contextual: .beside)
        }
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
