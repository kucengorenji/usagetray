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
    private var swipe = NotchSwipeTracker()
    /// Left and right over the player, for skipping tracks.
    private var skipSwipe = NotchSwipeTracker()
    /// Shift-scrolling through the tabs.
    private var tabScroll = NotchTabScroll()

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
        let inside = model.pointerIsInside(location) || NotchPanel.isPreviewing
        panel.ignoresMouseEvents = !inside && !model.isDragInside
        model.pointer(.panel, isInside: inside)
    }

    func mouseDown(at location: NSPoint, isLeft: Bool) {
        guard model.phase != .closed else { return }
        let inside = model.contains(location)
        if !inside, !NotchPanel.isPreviewing {
            model.send(.clickedOutside)
        } else if model.phase == .peek, isLeft, !model.isOverOwnControl(location) {
            // The peeking panel covers the sensor, so the click that opens
            // it lands here.
            model.send(.pressed)
        }
    }

    /// The other half of a click on the peeking notch. A press that began
    /// on the closed notch is released by the sensor, which keeps the
    /// mouse; this one then finds nothing pressed.
    func mouseUp(at location: NSPoint) {
        guard model.state.isPressed else { return }
        model.send(.released(inside: model.contains(location)))
    }

    /// A two-finger swipe down over the closed notch opens it; up over the
    /// open notch's top band or its tab bar closes it. Lower down, scrolling is the Tray's.
    /// Shift and scroll anywhere over the open notch steps through the tabs.
    /// Returns whether the event was used up here.
    func scrolled(_ event: NSEvent) -> Bool {
        if stepTabIfShiftScrolled(event) { return true }
        guard event.hasPreciseScrollingDeltas else { return false }
        skipIfSwipedSideways(event)
        let location = NSEvent.mouseLocation
        let overSensor = event.window === sensorWindow
        let overHeader = event.window === panel
            && location.y >= model.placement.screenFrame.maxY - model.headerHeight - NotchModel.tabBarHeight
            && model.shapeFrame.contains(location)
        guard overSensor || overHeader else { return false }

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
        return false
    }

    /// One tab per wheel click; on a trackpad, one per stretch of scrolling
    /// (`NotchTabScroll`). Either direction of the wheel, or of the
    /// sideways scroll Shift turns it into, counts.
    private func stepTabIfShiftScrolled(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.shift), model.phase == .open, event.window === panel,
              model.contains(NSEvent.mouseLocation)
        else {
            tabScroll.reset()
            return false
        }
        if event.phase == .began || event.phase == .mayBegin {
            tabScroll.reset()
        }
        // The glide after the fingers lift isn't more scrolling.
        guard event.momentumPhase.isEmpty else { return true }
        let raw = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        // As the hand moved, whatever natural scrolling says: the wheel
        // turning down, or fingers moving down, is the next tab.
        let delta = event.isDirectionInvertedFromDevice ? -raw : raw
        if let step = tabScroll.add(delta: delta, isPrecise: event.hasPreciseScrollingDeltas) {
            let tabs = NotchTab.allCases
            let index = tabs.firstIndex(of: model.state.tab) ?? 0
            let next = tabs[(index + step + tabs.count) % tabs.count]
            withAnimation(Motion.notchTab) { model.send(.tabSelected(next)) }
            if model.behaviour.hapticsEnabled {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
        }
        return true
    }

    /// Two fingers left skips to the next track, right goes back (D18).
    /// Only on the Music tab, over the open notch's body, and only for a
    /// gesture that is mostly sideways.
    private func skipIfSwipedSideways(_ event: NSEvent) {
        guard model.behaviour.gesturesEnabled, model.phase == .open, !event.modifierFlags.contains(.shift),
              model.state.tab == .music,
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
        NotchContextMenu.show(for: event, in: view, target: menuTarget)
    }

    private lazy var menuTarget = NotchMenuTarget { [weak self] in self?.model.send(.clicked) }
}
