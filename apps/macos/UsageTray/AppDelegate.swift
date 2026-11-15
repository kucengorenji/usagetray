import AppKit
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {
    /// First, before anything below touches ~/Library: shelves and settings
    /// kept under the app's old name are moved over (`LegacyMigration`).
    /// Stored properties initialise in order, so this runs ahead of
    /// `shelfManager`, which is what loads them.
    private let legacyDataMigrated: Void = LegacyMigration.runOnce

    /// The one instance, for the parts of the app that need it and have no
    /// other way to reach it.
    ///
    /// Not `NSApp.delegate as? AppDelegate`: under SwiftUI's
    /// `@NSApplicationDelegateAdaptor`, `NSApp.delegate` is SwiftUI's own
    /// forwarding object, so that cast is always nil — which is how the
    /// shelf's Settings… item and every Shortcuts action silently did
    /// nothing.
    private(set) weak static var shared: AppDelegate?

    override init() {
        super.init()
        Self.shared = self
    }

    var statusItem: NSStatusItem?
    let shelfManager = ShelfManager()
    /// The notch's Tray: one permanent list, loaded here so the launch sweep
    /// below knows its staged files are live.
    let tray = TrayModel(store: ShelfStore(persistence: .tray))
    /// Plan usage from `usagetray-core`, for the notch and the menu bar.
    let usage = UsageModel()
    private(set) lazy var notch = NotchCoordinator(tray: tray, media: MediaModel(), usage: usage)
    private var shakeDetectorStarted = false
    private var clickOutsideMonitors: [Any] = []
    private var settingsWindow: NSWindow?
    /// Owns everything about whether the shake gesture has the permissions it
    /// needs — asking, remembering a "Later", noticing a revocation, polling.
    private let shakePermissions = ShakePermissionCoordinator()
    /// Held so it stays alive alongside the status item's button.
    private var menuBarDropView: DropTargetView?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Opened from the disk image or Downloads: offer to move into
        // Applications first, before anything is set up in a copy that is
        // about to quit. The moved copy ejects the disk image it came from.
        if InstallLocation.offerMoveIfNeeded() {
            return
        }
        InstallLocation.ejectInstallerVolumeIfAsked()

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
        // Staged copies can outlive the items that made them — a shelf
        // cleared while a copy was still running, an item moved out by a
        // drag. Nothing else ever goes back for those. Every restored shelf's
        // items are live, not only the default's: keeping just the default
        // shelf's here deleted the files of every other shelf at each launch.
        // The Tray's too: it is not one of the shelves.
        let liveIDs = shelfManager.liveItemIDs.union(tray.store.items.map(\.id))
        ShelfStagingService.shared.removeOrphanedStaging(keepingItemIDs: liveIDs)
        InstantActionsService.removeExpiredArchives()

        // Setup Menu Bar Status Item
        setupStatusBar()

        // Dropover's other two ways to start a shelf: drop onto the menu bar
        // icon, or onto the notch. Neither needs any permission — they're
        // ordinary AppKit drag destinations, not event taps.
        startNotch()
        startUsage()
        startWatchedFolders()

        // The hotkey is registered via Carbon RegisterEventHotKey, which
        // needs no special permission, so it can start immediately.
        startHotkey()

        startMouseMonitors()

        // The shake gesture uses a CGEventTap, which needs both Accessibility
        // AND the separate Input Monitoring permission — either missing and
        // the tap still gets created successfully but simply never receives
        // real events, with no error of any kind. Gate it accordingly.
        startShakePermissionFlow()

        Log.app.info("🚀 UsageTray Agent initialized!")
    }

    func applicationWillTerminate(_ notification: Notification) {
        // save() queues its write, so quitting right after a drop, rename or
        // delete could take the process away with the write still pending.
        shelfManager.saveAll()
        ShelfPersistenceService.shared.flush()
        ShelfPersistenceService.tray.flush()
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
        // First launch: the welcome page asks for both permissions with
        // context, instead of two alerts arriving back to back.
        // Not under XCTest: the test host is this app with the user's own
        // defaults, and showing the page there marked it seen for real.
        let underTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let welcoming = !WelcomeWindow.hasBeenSeen && !underTest
        shakePermissions.start(prompting: !welcoming)
        if welcoming {
            showWelcome()
        }
    }

    @objc func showWelcome() {
        WelcomeWindow.shared.show { [weak self] in
            self?.showSummonedShelf()
        }
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem?.button else { return }

        // The app icon's drop falling into a tray, drawn as a template so
        // macOS tints it for light, dark and highlighted menu bars
        // (scripts/icon/render-menubar-icon.swift).
        let glyph = NSImage(named: "MenuBarIcon") ?? NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: nil)
        glyph?.isTemplate = true
        glyph?.accessibilityDescription = "UsageTray"
        button.image = glyph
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
        applyMenuBarIconVisibility()
    }

    /// Settings → Notch can hide the icon; the notch's own menu then reaches
    /// Settings.
    func applyMenuBarIconVisibility() {
        statusItem?.isVisible = NotchPreferences.showsMenuBarIcon
    }

    /// New files in a watched folder land on a shelf the way a drop on the
    /// menu bar does, and the shelf says where they came from.
    private func startWatchedFolders() {
        WatchedFolders.shared.onNewFiles = { [weak self] files, folder in
            guard let self else { return }
            presentDroppedItems(files.map { ShelfItem(url: $0) }, at: NSEvent.mouseLocation)
            shelfManager.activeShelf?.showStatus("New in \(folder.lastPathComponent)", kind: .info)
        }
        WatchedFolders.shared.reconcile()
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
    func showSummonedShelf() {
        let shelf = shelfManager.summonShelf()
        shelf.panel.show(anchor: NSEvent.mouseLocation, contextual: .beside)
    }

    func presentDroppedItems(_ items: [ShelfItem], at anchor: NSPoint) {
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
            guard !AppExclusions.frontmostIsExcluded else {
                Log.shake.info("⌃ Modifier-drag trigger ignored — the app in front is excluded.")
                return
            }
            Log.shake.info("⌃ Modifier-drag trigger — showing shelf.")
            self?.showSummonedShelf()
        }
        CursorShakeDetector.shared.applyModifierKey(AppPreferences.modifierTriggerKey)

        CursorShakeDetector.shared.onShakeDetected = { [weak self] in
            guard !AppExclusions.frontmostIsExcluded else {
                Log.shake.info("👋 Shake ignored — the app in front is excluded.")
                return
            }
            Log.shake.info("👋 Mouse Shake Detected -> Showing Shelf!")
            // Reuses the current shelf, unless it's pinned — in which case
            // this spins up a brand-new one instead of fighting over it.
            self?.showSummonedShelf()
        }
        CursorShakeDetector.shared.startMonitoring()
        Log.app.info("✅ Shake detector active.")
    }

    // Watches the mouse so a shelf can take the keyboard when it is
    // clicked, settle a drag that has just ended, and park itself against an
    // edge it was let go near.
    //
    // It deliberately does **not** dismiss a shelf when you click elsewhere
    // any more. That is not what Dropover does — a shelf stays until you
    // close it — and here it meant a shelf could vanish while you were
    // reaching for the very window you meant to drag something into. Esc,
    // the ✕ and the menu bar item are the ways to close one.

    private func startMouseMonitors() {
        let mouseDownMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        let mouseUpMask: NSEvent.EventTypeMask = [.leftMouseUp, .rightMouseUp]

        let handleMouseDown: (NSEvent) -> Void = { [weak self] _ in
            self?.focusShelf(containing: NSEvent.mouseLocation)
        }
        let handleMouseUp: (NSEvent) -> Void = { [weak self] _ in
            self?.hideShelvesAfterDragOut()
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
        // A drag that asked to move is settled by the panel when the drag
        // session ends, which knows whether anything accepted the drop. Only
        // a system that can't report that falls back to mouse up, where a
        // cancelled drag can't be told from a delivered one.
        // Let go over the shelf it came from, the drag never left it — it
        // was a reorder, or a change of mind. Whether this runs before or
        // after the shelf takes the drop isn't guaranteed, so it can't rely
        // on the reorder having cleared these flags first.
        let location = NSEvent.mouseLocation
        let releasedOverSource = { (shelf: ManagedShelf) in
            shelf.panel?.isVisible == true && shelf.panel?.frame.contains(location) == true
        }

        for shelf in shelfManager.shelves where !shelf.itemsToRemoveAfterDragOut.isEmpty {
            guard shelf.panel?.reportsDragEnd == false else { continue }
            guard !releasedOverSource(shelf) else {
                shelf.itemsToRemoveAfterDragOut.removeAll()
                continue
            }
            shelf.finishDragOut(operation: .copy)
        }

        for shelf in shelfManager.shelves where shelf.hidesAfterDragOut {
            shelf.hidesAfterDragOut = false
            guard !releasedOverSource(shelf) else { continue }
            guard !shelf.isPinned else { continue }
            shelf.panel?.hide()
        }
    }

    /// A click on a shelf gives it the keyboard.
    ///
    /// The panel is a `.nonactivatingPanel` so that *showing* a shelf never
    /// steals focus mid-drag — but that also meant a shelf you had clicked
    /// still didn't get key presses: ⌘C, Space and the arrows went on being
    /// handled by Finder, which is the app that was actually active. Clicking
    /// is a deliberate act, so it activates; arriving on screen still doesn't.
    private func focusShelf(containing location: NSPoint) {
        guard let shelf = shelfManager.shelves.first(where: { $0.panel?.isVisible ?? false && $0.panel?.frame.contains(location) ?? false }),
              let panel = shelf.panel
        else {
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        shelfManager.markActive(shelf)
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
        shelfManager.shelfToReopen?.clearContents()
    }

    /// Manages its own NSWindow rather than relying on SwiftUI's Settings
    /// scene (declared in UsageTrayApp only to satisfy App's Scene
    /// requirement — it's otherwise unused). Reaching that scene normally
    /// goes through the `showSettingsWindow:` selector, which SwiftUI only
    /// wires up when it builds a full standard app menu — something an
    /// `.accessory` (no Dock icon) app never gets, so that selector finds no
    /// responder here and silently does nothing.
    @objc func openSettings() {
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController().window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
