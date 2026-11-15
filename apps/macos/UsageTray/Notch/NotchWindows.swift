import AppKit
import Quartz
import SwiftUI

/// The closed notch's input: a window exactly over the notch that takes
/// hover, clicks and drags while the panel above it lets everything through.
///
/// Sized to the notch and nothing more — the same reasoning as the old
/// drop-to-notch target. On a notched Mac that area is opaque hardware where
/// a click can't land anyway, so covering it costs the menu bar nothing; on
/// a display without a notch it is the simulated notch, which is ours.
final class NotchSensorView: NSView {
    var onHover: ((Bool) -> Void)?
    var onClick: (() -> Void)?
    var onRightClick: ((NSEvent) -> Void)?
    var onDragInside: ((Bool) -> Void)?
    var onDrop: ((NSPasteboard) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes(DropTargetView.acceptedTypes)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(String(localized: "Open Notch"))
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("NotchSensorView is created in code only")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    /// Another app is in front; the first click still has to count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(false)
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?(event)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onDragInside?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragInside?(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onDragInside?(false)
    }

    /// Claims the drop synchronously: promised files can only be received
    /// from inside this call.
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDrop?(sender.draggingPasteboard)
        return true
    }
}

/// The notch's own window. A panel so it can take the keyboard (Esc, renaming
/// an item) without activating the app and pulling focus from whatever the
/// user is working in.
///
/// While the Tray is showing, it answers the keys a shelf does and controls
/// Quick Look, the way `FloatingPanel` does for a shelf.
final class NotchPanel: NSPanel, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    /// The Tray, while its tab is showing; nil otherwise.
    var trayIfShowing: () -> TrayModel? = { nil }

    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        false
    }

    static var isPreviewing: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    /// Text fields get their keys first: the responder chain reaches the
    /// window only after the rename field has passed on them.
    override func keyDown(with event: NSEvent) {
        guard let tray = trayIfShowing() else {
            super.keyDown(with: event)
            return
        }
        let space: UInt16 = 49, left: UInt16 = 123, right: UInt16 = 124, delete: UInt16 = 51
        let command = event.modifierFlags.contains(.command)

        switch (event.keyCode, command) {
        case (space, false):
            guard !tray.quickLookURLs.isEmpty else { return }
            if Self.isPreviewing {
                QLPreviewPanel.shared().orderOut(nil)
            } else {
                QLPreviewPanel.shared().makeKeyAndOrderFront(nil)
            }
        case (left, false), (right, false):
            let offset = event.keyCode == right ? 1 : -1
            if Self.isPreviewing, let panel = QLPreviewPanel.shared() {
                let index = QuickLookNavigation.index(from: panel.currentPreviewItemIndex, offset: offset, count: tray.quickLookURLs.count)
                panel.currentPreviewItemIndex = index
                tray.selectPreviewItem(at: index)
            } else {
                tray.moveSelection(by: offset)
            }
        case (delete, true):
            tray.clearContents()
        default:
            switch command ? event.charactersIgnoringModifiers?.lowercased() : nil {
            case "c": tray.copyContents()
            case "v": tray.pasteIntoShelf()
            case "a": tray.selectAll()
            default: super.keyDown(with: event)
            }
        }
    }

    // MARK: - Quick Look

    //
    // QuickLook declares these nonisolated; AppKit calls them on the main
    // thread, from the responder chain.

    override nonisolated func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { !(trayIfShowing()?.quickLookURLs.isEmpty ?? true) }
    }

    override nonisolated func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
            panel.currentPreviewItemIndex = trayIfShowing()?.quickLookSelectedIndex ?? 0
        }
    }

    override nonisolated func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        trayIfShowing()?.quickLookURLs.count ?? 0
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        guard let urls = trayIfShowing()?.quickLookURLs, urls.indices.contains(index) else { return nil }
        return urls[index] as NSURL
    }
}

/// One notch on one display: the sensor over the closed notch, the panel the
/// shape is drawn in, and the glue between them and the model.
final class NotchWindowController {
    let model: NotchModel
    let panel: NotchPanel
    let sensorWindow: NSWindow
    private let hostingView: DragReportingHostingView<NotchRootView>
    /// The last place a drag from outside was seen over the panel.
    private var lastDragPoint: CGPoint?
    private var swipe = NotchSwipeTracker()
    /// Left and right over the player, for skipping tracks.
    private var skipSwipe = NotchSwipeTracker()

    init(model: NotchModel) {
        self.model = model

        let sensor = NotchSensorView(frame: NSRect(origin: .zero, size: model.placement.notchRect.size))
        sensorWindow = NSWindow(contentRect: model.placement.notchRect, styleMask: [.borderless], backing: .buffered, defer: false)
        Self.configureOverlay(sensorWindow)
        sensorWindow.level = .statusBar
        sensorWindow.contentView = sensor
        sensorWindow.setFrame(model.placement.notchRect, display: false)

        panel = NotchPanel(
            contentRect: model.panelFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        Self.configureOverlay(panel)
        // Above the sensor, so the open notch takes the pointer from it.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.ignoresMouseEvents = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.appearance = NSAppearance(named: .darkAqua)

        hostingView = DragReportingHostingView(rootView: NotchRootView(model: model))
        hostingView.frame = NSRect(origin: .zero, size: model.panelFrame.size)
        hostingView.autoresizingMask = [.width, .height]
        panel.contentView = hostingView
        panel.setFrame(model.panelFrame, display: false)

        wireSensor(sensor)
        wirePanel()
        model.onPhaseChange = { [weak self] from, to in self?.phaseChanged(from: from, to: to) }

        syncSensorFrame()
        sensorWindow.orderFrontRegardless()
        panel.orderFrontRegardless()
    }

    private static func configureOverlay(_ window: NSWindow) {
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    func teardown() {
        model.onPhaseChange = nil
        hostingView.onDrop = nil
        hostingView.onDropTargetChanged = nil
        sensorWindow.orderOut(nil)
        panel.orderOut(nil)
        sensorWindow.contentView = nil
        panel.contentView = nil
    }

    // MARK: - Visibility

    private(set) var isHidden = false

    /// Off screen while a fullscreen app owns the display, or the Mac is
    /// locked. An open notch closes first, so it comes back closed.
    func setHidden(_ hidden: Bool) {
        guard hidden != isHidden else { return }
        isHidden = hidden
        if hidden {
            if model.phase != .closed {
                model.send(.clickedOutside)
            }
            sensorWindow.orderOut(nil)
            panel.orderOut(nil)
        } else {
            sensorWindow.orderFrontRegardless()
            panel.orderFrontRegardless()
        }
    }

    // MARK: - Wiring

    private func wireSensor(_ sensor: NotchSensorView) {
        sensor.onHover = { [weak self] inside in self?.model.pointer(.sensor, isInside: inside) }
        sensor.onClick = { [weak self] in self?.model.send(.clicked) }
        sensor.onRightClick = { [weak self] event in self?.showMenu(for: event, in: sensor) }
        sensor.onDragInside = { [weak self] inside in self?.model.drag(.sensor, isInside: inside) }
        sensor.onDrop = { [weak self] pasteboard in
            guard let self else { return }
            model.tray.receiveDrop(from: pasteboard)
            model.dragEnded()
            updatePointer(at: NSEvent.mouseLocation)
        }
    }

    private func wirePanel() {
        model.tray.anchorWindow = panel
        panel.trayIfShowing = { [weak model] in
            guard let model, model.phase == .open, model.state.tab == .tray else { return nil }
            return model.tray
        }
        hostingView.onDropTargetChanged = { [weak self] targeted in
            guard let self else { return }
            model.drag(.panel, isInside: targeted)
            if !targeted {
                lastDragPoint = nil
                model.tray.airDropTargeted = false
            }
        }
        hostingView.onDragMoved = { [weak self] point in
            guard let self else { return }
            lastDragPoint = point
            model.tray.airDropTargeted = model.tray.airDropZoneFrame?.contains(point) ?? false
        }
        hostingView.onDrop = { [weak self] pasteboard in
            guard let self else { return }
            let onAirDrop = lastDragPoint.flatMap { point in model.tray.airDropZoneFrame?.contains(point) } ?? false
            if onAirDrop {
                model.tray.airDrop(from: pasteboard)
            } else {
                model.tray.receiveDrop(from: pasteboard)
            }
            model.tray.airDropTargeted = false
            lastDragPoint = nil
            model.dragEnded()
            updatePointer(at: NSEvent.mouseLocation)
        }
        hostingView.onDragEnded = { [weak self] operation in
            self?.model.tray.finishDragOut(operation: operation)
            // A drag out of the Tray is over; where the pointer ended up
            // decides whether the notch stays.
            ShelfItemDrag.origin = nil
            CursorShakeDetector.shared.isDraggingFromOwnShelf = false
            self?.updatePointer(at: NSEvent.mouseLocation)
        }
    }

    // MARK: - Phases

    private func phaseChanged(from: NotchPhase, to: NotchPhase) {
        switch to {
        case .closed:
            panel.ignoresMouseEvents = true
            model.pointer(.panel, isInside: false)
            model.tray.selectedIDs.removeAll()
            syncSensorFrame()
            relinquishKeyboard()
        case .peek, .open:
            panel.ignoresMouseEvents = false
            // Now, not on the next mouse move: the panel is about to cover
            // the sensor, whose exit would otherwise land first and start
            // closing a notch the pointer never left.
            updatePointer(at: NSEvent.mouseLocation)
            if to == .open, !model.isDragInside {
                panel.makeKey()
            }
        }
    }

    /// Live content widens the closed notch; the sensor widens with it, so
    /// the wings answer the pointer like the rest of the notch.
    func activityChanged(_ active: Bool) {
        model.send(.activityChanged(active))
        syncSensorFrame()
    }

    private func syncSensorFrame() {
        guard model.phase == .closed else { return }
        let frame = model.shapeFrame
        guard sensorWindow.frame != frame else { return }
        sensorWindow.setFrame(frame, display: false)
    }

    /// The panel took the keyboard when it opened; once closed it must give
    /// it back, or typing would keep going to an invisible window. Ordering
    /// a window out is the one way to drop key status without activating
    /// something else, and it is put straight back.
    private func relinquishKeyboard() {
        guard panel.isKeyWindow else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, model.phase == .closed, panel.isKeyWindow else { return }
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
    }

    // MARK: - Pointer, from the coordinator's monitors

    /// The open notch lets the pointer through outside its shape, so a click
    /// beside it reaches the menu bar or the app underneath.
    func updatePointer(at location: NSPoint) {
        guard model.phase != .closed else { return }
        // Moving to a Quick Look preview of the Tray isn't leaving it.
        let inside = model.contains(location) || NotchPanel.isPreviewing
        panel.ignoresMouseEvents = !inside && !model.isDragInside
        model.pointer(.panel, isInside: inside)
    }

    func mouseDown(at location: NSPoint) {
        guard model.phase != .closed else { return }
        let inside = model.contains(location)
        if !inside, !NotchPanel.isPreviewing {
            model.send(.clickedOutside)
        } else if model.phase == .peek {
            // The peeking panel covers the sensor, so the click that opens
            // it lands here.
            model.send(.clicked)
        }
    }

    /// A two-finger swipe down over the closed notch opens it; up over the
    /// open notch's top band closes it. Lower down, scrolling is the Tray's.
    func scrolled(_ event: NSEvent) {
        guard event.hasPreciseScrollingDeltas else { return }
        skipIfSwipedSideways(event)
        let location = NSEvent.mouseLocation
        let overSensor = event.window === sensorWindow
        let overHeader = event.window === panel
            && location.y >= model.placement.screenFrame.maxY - model.headerHeight
            && model.shapeFrame.contains(location)
        guard overSensor || overHeader else { return }

        if event.phase == .began {
            swipe.begin()
        }
        let delta = NotchSwipeTracker.fingerDownDelta(
            scrollingDeltaY: event.scrollingDeltaY,
            isDirectionInverted: event.isDirectionInvertedFromDevice
        )
        switch swipe.add(fingerDownDelta: delta) {
        case .down: model.send(.swipedDown)
        case .up: model.send(.swipedUp)
        case nil: break
        }
    }

    /// Two fingers left skips to the next track, right goes back (D18).
    /// Only on the Home and Music tabs, over the open notch's body, and only
    /// for a gesture that is mostly sideways.
    private func skipIfSwipedSideways(_ event: NSEvent) {
        guard model.behaviour.gesturesEnabled, model.phase == .open,
              model.state.tab == .home || model.state.tab == .music,
              model.media.nowPlaying != nil, event.window === panel,
              model.shapeFrame.contains(NSEvent.mouseLocation)
        else {
            return
        }
        if event.phase == .began {
            skipSwipe.begin()
        }
        guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return }
        let rightward = NotchSwipeTracker.fingerDownDelta(
            scrollingDeltaY: event.scrollingDeltaX,
            isDirectionInverted: event.isDirectionInvertedFromDevice
        )
        switch skipSwipe.add(fingerDownDelta: rightward) {
        case .down: model.media.previous()
        case .up: model.media.next()
        case nil: break
        }
    }

    // MARK: - Menu

    private func showMenu(for event: NSEvent, in view: NSView) {
        let menu = NSMenu()
        let delegate = AppDelegate.shared
        let open = NSMenuItem(title: String(localized: "Open Notch"), action: #selector(NotchMenuTarget.open), keyEquivalent: "")
        open.target = menuTarget
        menu.addItem(open)
        let shelf = NSMenuItem(title: String(localized: "Show Shelf"), action: #selector(AppDelegate.toggleShelf), keyEquivalent: "")
        shelf.target = delegate
        menu.addItem(shelf)
        menu.addItem(.separator())
        let settings = NSMenuItem(title: String(localized: "Settings…"), action: #selector(AppDelegate.openSettings), keyEquivalent: ",")
        settings.target = delegate
        menu.addItem(settings)
        let quit = NSMenuItem(title: String(localized: "Quit UsageTray"), action: #selector(AppDelegate.quitApp), keyEquivalent: "q")
        quit.target = delegate
        menu.addItem(quit)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    private lazy var menuTarget = NotchMenuTarget { [weak self] in self?.model.send(.clicked) }
}

/// An Objective-C target for the notch's own menu items.
final class NotchMenuTarget: NSObject {
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
    }

    @objc func open() {
        action()
    }
}
