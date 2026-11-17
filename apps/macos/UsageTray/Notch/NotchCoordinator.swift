import AppKit
import Combine

/// Every notch on every display, and the event monitors they share.
///
/// One notch per chosen display (`NotchDisplayMode`), all showing the same
/// Tray. Rebuilt whenever the display setup changes — plugging in a monitor,
/// closing the lid, changing resolution all move, add or remove notches.
final class NotchCoordinator {
    let tray: TrayModel
    let media: MediaModel
    let usage: UsageModel
    private(set) var controllers: [NotchWindowController] = []
    private var monitors: [Any] = []
    private var trayCount: AnyCancellable?
    private var isRunning = false
    private var isLocked = false
    private var visibilityTimer: Timer?
    private var visibilityObservers: [(NotificationCenter, NSObjectProtocol)] = []

    init(tray: TrayModel, media: MediaModel, usage: UsageModel) {
        self.tray = tray
        self.media = media
        self.usage = usage
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        installMonitors()
        observeVisibility()
        trayCount = tray.store.$items
            .map(\.isEmpty)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                // Published before the change lands; read it after.
                DispatchQueue.main.async { self?.activityChanged() }
            }
        media.onLiveChange = { [weak self] _ in self?.activityChanged() }
        // Not in the test host: it is this app, and media would start a
        // helper process and ask to control the browser mid-test.
        if NotchPreferences.mediaEnabled, !Self.isUnderTest {
            media.start()
        }
        rebuild()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        for monitor in monitors {
            NSEvent.removeMonitor(monitor)
        }
        monitors.removeAll()
        trayCount = nil
        for (center, observer) in visibilityObservers {
            center.removeObserver(observer)
        }
        visibilityObservers.removeAll()
        visibilityTimer?.invalidate()
        visibilityTimer = nil
        media.onLiveChange = nil
        media.stop()
        teardownControllers()
    }

    /// Applies a change made in Settings.
    func refresh() {
        guard NotchPreferences.isEnabled else {
            stop()
            return
        }
        if isRunning {
            rebuild()
        } else {
            start()
        }
    }

    /// Opens the notch on the main display (or the first one) on a tab.
    func open(tab: NotchTab) {
        let main = NSScreen.main?.frame
        guard let controller = controllers.first(where: { $0.model.placement.screenFrame == main }) ?? controllers.first,
              !controller.isHidden
        else { return }
        controller.model.send(.tabSelected(tab))
        controller.model.send(.clicked)
    }

    /// Usage changed: a limit may have crossed into, or out of, what the
    /// closed notch shows.
    func usageChanged() {
        guard isRunning else { return }
        for controller in controllers {
            controller.syncPanelFrame()
        }
        activityChanged()
    }

    /// Opening the notch is seeing its usage warning: the closed notch goes
    /// back to what else it has (media, the Tray) or to plain, until a new
    /// warning comes up.
    private func notchOpened() {
        guard usage.unseenWarning != nil else { return }
        usage.markWarningSeen()
        activityChanged()
    }

    private func activityChanged() {
        let active = NotchModel.activity(tray: tray, media: media, usage: usage) != nil
        if active, !wasActive { measureMenuBarIcons() }
        wasActive = active
        for controller in controllers {
            controller.activityChanged(active)
        }
    }

    /// Whether the closed notch showed something last time it was asked.
    private var wasActive = false
    /// A measurement of the menu bar's icons is under way.
    private var isMeasuringIcons = false

    /// Each time the wings come out, where the menu bar's icons are now —
    /// they come and go with the apps that own them — so the wings stop
    /// short of them. Takes a moment, off the main actor; until it's back
    /// the wings keep the width they had.
    private func measureMenuBarIcons() {
        guard !isMeasuringIcons else { return }
        isMeasuringIcons = true
        let screens = NSScreen.screens.map(\.frame)
        Task { [weak self] in
            let distances = await Task.detached(priority: .utility) {
                MenuBarIcons.distancesFromRightEdge(screens: screens)
            }.value
            guard let self else { return }
            isMeasuringIcons = false
            for controller in controllers {
                controller.fitActivityWings(iconDistances: distances)
            }
        }
    }

    /// Settings → Notch changed how the notch opens.
    func applyBehaviour() {
        let behaviour = NotchPreferences.behaviour
        for controller in controllers {
            controller.model.behaviour = behaviour
        }
    }

    /// Settings → Notch changed the open notch's material.
    func applyAppearance() {
        let appearance = NotchPreferences.appearance
        for controller in controllers {
            controller.model.appearance = appearance
        }
    }

    static var isUnderTest: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    func applyMediaEnabled() {
        guard isRunning else { return }
        if NotchPreferences.mediaEnabled {
            media.start()
        } else {
            media.stop()
        }
    }

    @objc private func screensChanged() {
        rebuild()
    }

    private func rebuild() {
        teardownControllers()
        let screens = NSScreen.screens.map(NotchGeometry.screen)
        let placements = NotchGeometry.placements(for: screens, mode: NotchPreferences.displayMode)
        let behaviour = NotchPreferences.behaviour
        controllers = placements.map { placement in
            let controller = NotchWindowController(model: NotchModel(placement: placement, tray: tray, media: media, usage: usage, behaviour: behaviour))
            controller.onOpen = { [weak self] in self?.notchOpened() }
            return controller
        }
        Log.app.info("Notch on \(placements.count, privacy: .public) display(s).")
        updateVisibility()
        AppDelegate.shared?.applyMenuBarIconVisibility()
        // New notches, maybe on new displays: where are the icons now.
        measureMenuBarIcons()
    }

    // MARK: - Visibility

    /// Workspace events check immediately, then again after the transition.
    /// A coalesced window check also catches same-app fullscreen changes.
    private func observeVisibility() {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let recheck: @MainActor () -> Void = { [weak self] in
            self?.updateVisibility()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { self?.updateVisibility() }
        }
        let lock: (Bool) -> @MainActor () -> Void = { locked in
            { [weak self] in
                self?.isLocked = locked
                self?.updateVisibility()
            }
        }
        func observe(_ center: NotificationCenter, _ name: Notification.Name, _ handler: @escaping @MainActor () -> Void) {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { handler() }
            }
            visibilityObservers.append((center, observer))
        }
        observe(workspace, NSWorkspace.activeSpaceDidChangeNotification, recheck)
        observe(workspace, NSWorkspace.didActivateApplicationNotification, recheck)
        observe(distributed, Notification.Name("com.apple.screenIsLocked"), lock(true))
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked"), lock(false))
        observe(distributed, Notification.Name("com.apple.screensaver.didstart"), lock(true))
        observe(distributed, Notification.Name("com.apple.screensaver.didstop"), lock(false))
    }

    func updateVisibility() {
        let hides = NotchPreferences.hidesInFullscreen
        if hides, !isLocked, isRunning, !Self.isUnderTest {
            startVisibilityPolling()
        } else {
            visibilityTimer?.invalidate()
            visibilityTimer = nil
        }
        let windows = hides && !isLocked ? NotchVisibility.onScreenWindows() : []
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for controller in controllers {
            let bounds = CGDisplayBounds(controller.model.placement.displayID)
            let fullscreen = hides && NotchVisibility.isFullscreen(windows: windows, displayBounds: bounds, ownPID: ownPID)
            let visible = NotchVisibility.isVisible(hidesInFullscreen: hides, isFullscreen: fullscreen, isLocked: isLocked)
            controller.setHidden(!visible, animated: !isLocked)
        }
    }

    /// VLC can resize into fullscreen without a Space or activation event.
    private func startVisibilityPolling() {
        guard visibilityTimer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateVisibility() }
        }
        timer.tolerance = 0.15
        RunLoop.main.add(timer, forMode: .common)
        visibilityTimer = timer
    }

    private func teardownControllers() {
        for controller in controllers {
            controller.teardown()
        }
        controllers.removeAll()
    }

    // MARK: - Monitors

    /// Mouse monitors need no permission — only key events from other apps
    /// do, and the only key handled here (Esc) is one sent to the notch
    /// itself, which a local monitor sees.
    private func installMonitors() {
        let moved: NSEvent.EventTypeMask = [.mouseMoved]
        let downs: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]

        let onMove: (NSEvent) -> Void = { [weak self] event in
            let location = NSEvent.mouseLocation
            for controller in self?.controllers ?? [] {
                controller.updatePointer(at: location, delta: NSPoint(x: event.deltaX, y: event.deltaY))
            }
        }
        let onDown: (NSEvent) -> Void = { [weak self] event in
            let location = NSEvent.mouseLocation
            for controller in self?.controllers ?? [] {
                controller.mouseDown(at: location, isLeft: event.type == .leftMouseDown)
            }
        }

        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: moved, handler: onMove),
            NSEvent.addLocalMonitorForEvents(matching: moved) { event in
                onMove(event)
                return event
            },
            NSEvent.addGlobalMonitorForEvents(matching: downs, handler: onDown),
            NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
                self?.controllers.forEach { $0.mouseUp(at: NSEvent.mouseLocation) }
            },
            NSEvent.addLocalMonitorForEvents(matching: downs.union(.leftMouseUp)) { [weak self] event in
                if event.type == .leftMouseUp {
                    self?.controllers.forEach { $0.mouseUp(at: NSEvent.mouseLocation) }
                } else {
                    onDown(event)
                }
                return event
            },
            NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                var used = false
                for controller in self?.controllers ?? [] {
                    used = controller.scrolled(event) || used
                }
                return used ? nil : event
            },
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53, let self else { return event } // Esc
                let open = controllers.filter { $0.model.phase != .closed && $0.panel.isKeyWindow }
                guard !open.isEmpty else { return event }
                // Esc in a rename field cancels the rename, not the notch.
                guard !open.contains(where: { $0.panel.firstResponder is NSText }) else { return event }
                for controller in open {
                    controller.model.send(.escapePressed)
                }
                return nil
            }
        ].compactMap { $0 }
    }
}
