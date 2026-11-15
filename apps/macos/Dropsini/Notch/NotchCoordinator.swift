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
    private(set) var controllers: [NotchWindowController] = []
    private var monitors: [Any] = []
    private var trayCount: AnyCancellable?
    private var isRunning = false

    init(tray: TrayModel, media: MediaModel) {
        self.tray = tray
        self.media = media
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
        trayCount = tray.store.$items
            .map(\.isEmpty)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                // Published before the change lands; read it after.
                DispatchQueue.main.async { self?.activityChanged() }
            }
        media.onLiveChange = { [weak self] _ in self?.activityChanged() }
        media.start()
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

    private func activityChanged() {
        let active = NotchModel.hasActivity(tray: tray, media: media)
        for controller in controllers {
            controller.activityChanged(active)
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
            NotchWindowController(model: NotchModel(placement: placement, tray: tray, media: media, behaviour: behaviour))
        }
        Log.app.info("Notch on \(placements.count, privacy: .public) display(s).")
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

        let onMove: (NSEvent) -> Void = { [weak self] _ in
            let location = NSEvent.mouseLocation
            for controller in self?.controllers ?? [] {
                controller.updatePointer(at: location)
            }
        }
        let onDown: (NSEvent) -> Void = { [weak self] _ in
            let location = NSEvent.mouseLocation
            for controller in self?.controllers ?? [] {
                controller.mouseDown(at: location)
            }
        }

        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: moved, handler: onMove),
            NSEvent.addLocalMonitorForEvents(matching: moved) { event in
                onMove(event)
                return event
            },
            NSEvent.addGlobalMonitorForEvents(matching: downs, handler: onDown),
            NSEvent.addLocalMonitorForEvents(matching: downs) { event in
                onDown(event)
                return event
            },
            NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                for controller in self?.controllers ?? [] {
                    controller.scrolled(event)
                }
                return event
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
