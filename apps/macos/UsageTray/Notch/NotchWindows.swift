import AppKit
import Quartz
import SwiftUI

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
            toggleQuickLook(tray)
        case (left, false), (right, false):
            step(tray, by: event.keyCode == right ? 1 : -1)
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

    /// Space shows or hides the preview of what is selected.
    private func toggleQuickLook(_ tray: TrayModel) {
        guard !tray.quickLookURLs.isEmpty else { return }
        if Self.isPreviewing {
            QLPreviewPanel.shared().orderOut(nil)
        } else {
            QLPreviewPanel.shared().makeKeyAndOrderFront(nil)
        }
    }

    /// ← → move through the preview while it is up, the selection otherwise.
    private func step(_ tray: TrayModel, by offset: Int) {
        if Self.isPreviewing, let panel = QLPreviewPanel.shared() {
            let index = QuickLookNavigation.index(from: panel.currentPreviewItemIndex, offset: offset, count: tray.quickLookURLs.count)
            panel.currentPreviewItemIndex = index
            tray.selectPreviewItem(at: index)
        } else {
            tray.moveSelection(by: offset)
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
    private var edgePush = NotchEdgePush()
    private lazy var scrollRouter = NotchScrollRouter(model: model, panel: panel, sensorWindow: sensorWindow)
    /// Called when this notch opens fully.
    var onOpen: (() -> Void)?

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
        // Panels fade out on orderOut by default, in the window server where
        // no NSAnimationContext reaches. Every show and hide here is animated
        // by alpha or SwiftUI instead, and `relinquishKeyboard` reorders the
        // panel in place: with the fade, the closed notch would blink out and
        // back a moment after closing.
        window.animationBehavior = .none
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
    private var visibilityTransition = UUID()

    /// Off screen while a fullscreen app owns the display, or the Mac is
    /// locked. An open notch closes first, so it comes back closed.
    func setHidden(_ hidden: Bool, animated: Bool = true) {
        guard hidden != isHidden else { return }
        isHidden = hidden
        let transition = UUID()
        visibilityTransition = transition
        let duration: TimeInterval = animated && !Motion.isReduced ? 0.18 : 0
        if hidden {
            edgePush.reset()
            if model.phase != .closed {
                model.send(.clickedOutside)
            }
            sensorWindow.orderOut(nil)
            panel.ignoresMouseEvents = true
            if duration == 0 {
                panel.alphaValue = 0
                panel.orderOut(nil)
            } else {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = duration
                    context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    panel.animator().alphaValue = 0
                } completionHandler: { [weak self] in
                    guard let self, isHidden, visibilityTransition == transition else { return }
                    panel.orderOut(nil)
                }
            }
        } else {
            if !panel.isVisible { panel.alphaValue = 0 }
            panel.orderFrontRegardless()
            sensorWindow.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().alphaValue = 1
            }
        }
    }

    // MARK: - Wiring

    private func wireSensor(_ sensor: NotchSensorView) {
        sensor.onHover = { [weak self] inside in self?.model.pointer(.sensor, isInside: inside) }
        sensor.onClick = { [weak self] in self?.model.send(.clicked) }
        sensor.onPress = { [weak self] in self?.model.send(.pressed) }
        sensor.onRelease = { [weak self] inside in self?.model.send(.released(inside: inside)) }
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
        if to == .open { onOpen?() }
        switch to {
        case .closed:
            edgePush.reset()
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

    /// Narrows the wings so they don't cover the first menu bar icon right
    /// of the notch — macOS puts the icons as close to the notch as they
    /// fit, and a full menu bar has one right beside it — or, with no room
    /// for a wing there at all, puts both wings left of the camera.
    /// `iconDistances` are from `MenuBarIcons.distancesFromRightEdge`.
    func fitActivityWings(iconDistances: [CGFloat]) {
        let screen = model.placement.screenFrame
        let wing = NotchGeometry.activityWing(
            notchMaxX: model.placement.notchRect.maxX,
            iconMinXs: iconDistances.map { screen.maxX - $0 },
            flare: NotchModel.activityFlare,
            minimum: NotchModel.minActivityWing,
            maximum: NotchModel.maxActivityWing
        )
        let width = wing ?? NotchModel.maxActivityWing
        let onLeft = wing == nil
        guard width != model.activityWing || onLeft != model.wingsOnLeft else { return }
        withAnimation(Motion.smooth) {
            model.activityWing = width
            model.wingsOnLeft = onLeft
        }
        syncSensorFrame()
    }

    /// The panel is as big as the largest tab, and Usage grows with the
    /// accounts in it: keep the panel big enough, anchored to the top.
    func syncPanelFrame() {
        let frame = model.panelFrame
        guard panel.frame != frame else { return }
        panel.setFrame(frame, display: true)
    }

    private func syncSensorFrame() {
        guard model.phase == .closed else { return }
        let frame = model.shapeFrame
        guard sensorWindow.frame != frame else { return }
        sensorWindow.setFrame(frame, display: false)
    }

    /// The panel took the keyboard when it opened; once closed and settled it
    /// must give it back, or typing would keep going to an invisible window.
    private func relinquishKeyboard() {
        guard panel.isKeyWindow else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, !isHidden, model.phase == .closed, panel.isKeyWindow else { return }
            // Both in one transaction, so the window server never draws a
            // frame without the closed notch.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            panel.orderOut(nil)
            panel.orderFrontRegardless()
            CATransaction.commit()
        }
    }

    // MARK: - Pointer, from the coordinator's monitors

    /// The open notch lets the pointer through outside its shape, so a click
    /// beside it reaches the menu bar or the app underneath.
    func updatePointer(at location: NSPoint, delta: NSPoint = .zero) {
        guard !isHidden else { return }
        let inside = model.pointerIsInside(location) || NotchPanel.isPreviewing
        if model.phase == .closed {
            model.pointer(.sensor, isInside: inside)
            if edgePush.update(at: location, delta: delta, target: model.shapeFrame) {
                model.send(.edgePushed)
            }
        } else {
            panel.ignoresMouseEvents = !inside && !model.isDragInside
            model.pointer(.panel, isInside: inside)
        }
    }

    func mouseDown(at location: NSPoint, isLeft: Bool) {
        guard !isHidden else { return }
        let inside = model.contains(location)
        if !inside, !NotchPanel.isPreviewing {
            model.send(.clickedOutside)
        } else if model.phase == .peek, isLeft, !model.isOverOwnControl(location) {
            model.send(.pressed)
        }
    }

    /// Also receives global mouse-up: macOS may own the menu bar's topmost
    /// pixel, even though the notch sensor owns the rest of the target.
    func mouseUp(at location: NSPoint) {
        guard !isHidden, model.state.isPressed else { return }
        model.send(.released(inside: model.contains(location)))
    }

    /// Every scroll over the panel or the sensor (`NotchScrollRouter`).
    func scrolled(_ event: NSEvent) -> Bool {
        scrollRouter.scrolled(event)
    }

    // MARK: - Menu

    private func showMenu(for event: NSEvent, in view: NSView) {
        NotchContextMenu.show(for: event, in: view, target: menuTarget)
    }

    private lazy var menuTarget = NotchMenuTarget { [weak self] in self?.model.send(.clicked) }
}
