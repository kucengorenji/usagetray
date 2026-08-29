import AppKit
import Quartz
import SwiftUI

/// Where a panel should sit relative to the point it's summoned from, and
/// the geometry that follows from it. A standalone type rather than a nested
/// one so it can hold the shared metrics (a generic class can't have static
/// stored properties) and so the rules stay testable without specialising
/// `FloatingPanel` on some arbitrary content type.
enum PanelPlacement: Equatable {
    /// Alongside the point, never underneath it — for the cursor.
    case beside
    /// Hanging below the point — for the menu bar icon or the notch.
    case below
    /// Pinned to a screen corner, ignoring wherever the gesture happened.
    /// For people who would rather always look in the same place than have
    /// the shelf follow them.
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    /// Middle of the screen.
    case centre

    /// Gap between the anchor point and the panel's nearest edge.
    static let anchorGap: CGFloat = 20
    /// Minimum breathing room between the panel and the screen's edges.
    static let screenMargin: CGFloat = 10

    /// Pure geometry, split out so the placement rules are unit-testable
    /// without a real screen or a live panel.
    ///
    /// `.beside` deliberately puts the panel *next to* the anchor rather than
    /// centred underneath it (what this used to do). The shelf's whole
    /// purpose is to appear mid-drag, and a panel centred on the cursor is
    /// both covered by the drag image — which macOS renders down and to the
    /// right of the pointer — and already under the pointer the instant it
    /// appears, so it flickers straight into its drop-targeted state. Left of
    /// the cursor keeps it clear of the drag image; it mirrors to the right
    /// only when the left side has no room.
    func origin(anchor: NSPoint, panelSize: NSSize, screenFrame: NSRect) -> NSPoint {
        var x: CGFloat
        var y: CGFloat

        switch self {
        case .beside:
            x = anchor.x - Self.anchorGap - panelSize.width
            if x < screenFrame.minX + Self.screenMargin {
                x = anchor.x + Self.anchorGap
            }
            // Vertically centred on the anchor, so the shelf reads as
            // sitting beside the pointer rather than above or below it.
            y = anchor.y - (panelSize.height / 2)

        case .below:
            x = anchor.x - (panelSize.width / 2)
            y = anchor.y - Self.anchorGap - panelSize.height

        // The fixed placements ignore the anchor entirely — that is the
        // point of them. Insets are the screen margin, so a corner shelf
        // sits clear of the menu bar and the Dock rather than against them.
        case .topLeft:
            x = screenFrame.minX + Self.screenMargin
            y = screenFrame.maxY - panelSize.height - Self.screenMargin

        case .topRight:
            x = screenFrame.maxX - panelSize.width - Self.screenMargin
            y = screenFrame.maxY - panelSize.height - Self.screenMargin

        case .bottomLeft:
            x = screenFrame.minX + Self.screenMargin
            y = screenFrame.minY + Self.screenMargin

        case .bottomRight:
            x = screenFrame.maxX - panelSize.width - Self.screenMargin
            y = screenFrame.minY + Self.screenMargin

        case .centre:
            x = screenFrame.midX - (panelSize.width / 2)
            y = screenFrame.midY - (panelSize.height / 2)
        }

        x = Self.clamp(x, min: screenFrame.minX + Self.screenMargin, max: screenFrame.maxX - panelSize.width - Self.screenMargin)
        y = Self.clamp(y, min: screenFrame.minY + Self.screenMargin, max: screenFrame.maxY - panelSize.height - Self.screenMargin)

        return NSPoint(x: x, y: y)
    }

    /// A screen smaller than the panel would give an inverted range, which
    /// `min(max(...))` resolves silently but arbitrarily; pinning to the
    /// lower bound keeps the panel's top-left corner on screen.
    private static func clamp(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
        guard upper > lower else { return lower }
        return Swift.min(Swift.max(value, lower), upper)
    }
}

/// Supplies the URLs (and current selection) a `FloatingPanel` should show
/// in Quick Look — implemented by `ManagedShelf`.
protocol QuickLookProviding: AnyObject {
    var quickLookURLs: [URL] { get }
    var quickLookSelectedIndex: Int { get }
}

/// The keyboard commands a shelf answers while its panel is focused.
///
/// Dropover registers the same set per shelf — copy, paste, clear, close —
/// and they are the ones that need no pointer at all once a shelf is up.
protocol ShelfKeyCommandHandling: AnyObject {
    func copyContents()
    func pasteIntoShelf()
    func clearContents()
}

/// QLPreviewPanelDataSource/Delegate conformance and its @objc members have
/// to live in the class body, not an extension: Swift disallows @objc members
/// (and @objc-protocol conformances) in extensions of a generic class.
class FloatingPanel<Content: View>: NSPanel, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    /// Optional, and separate from NSWindow's own `contentView`, on purpose:
    /// `teardownContent()` needs to release *this* strong reference too. Nil-ing
    /// just `self.contentView` wouldn't be enough — this field would still hold
    /// the SwiftUI view tree (and whatever it observes) alive on its own.
    private var hostingView: NSHostingView<Content>?

    /// Set by whoever owns this panel (see `ShelfManager`) so spacebar can
    /// preview whatever that shelf currently holds.
    weak var quickLookProvider: QuickLookProviding?
    /// The shelf this panel belongs to, for its keyboard commands.
    weak var keyCommandHandler: ShelfKeyCommandHandling?

    init(contentView: Content) {
        let hosting = NSHostingView(rootView: contentView)
        hostingView = hosting

        super.init(
            contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
            // .utilityWindow + .hudWindow both imply a titled window, which
            // directly contradicts .borderless — dropping them is what
            // actually keeps this a plain floating panel with no window
            // chrome.
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        // Deliberately false: with this on, dragging a row to drag an item
        // *out* of the shelf (ShelfItemRow's .onDrag) kept getting
        // interpreted as "drag the window" instead — AppKit's
        // window-background-drag handling can win that race against a
        // SwiftUI drag gesture. The panel always repositions itself near
        // the cursor on its own (showNearMouse()) anyway, so manual
        // repositioning isn't something actually lost here.
        isMovableByWindowBackground = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false

        self.contentView = hosting
    }

    /// Releases this panel's SwiftUI content — breaking the retain cycle
    /// back through the hosted view to whatever it observes (e.g.
    /// ShelfView's `shelf: ManagedShelf`) — so it can actually deallocate.
    /// Call only once this panel is being discarded for good; `showNearMouse`
    /// becomes a no-op afterwards.
    func teardownContent() {
        contentView = nil
        hostingView = nil
    }

    /// Positions the panel near the cursor, on whichever screen the cursor
    /// actually is on, and resizes it to match the SwiftUI content's current
    /// ideal size (the shelf's height changes between empty/populated states).
    func showNearMouse() {
        show(near: NSEvent.mouseLocation, placement: .beside)
    }

    /// Shows the panel where the user asked shelves to appear. The anchor is
    /// only used by `.nearCursor`; every other position ignores it.
    func show(anchor: NSPoint, contextual: PanelPlacement, position: ShelfPosition = AppPreferences.shelfPosition) {
        show(near: anchor, placement: position.placement(contextual: contextual))
    }

    /// Positions the panel relative to `point` (in screen coordinates) and
    /// orders it front.
    func show(near point: NSPoint, placement: PanelPlacement = .beside) {
        // A torn-down panel (see teardownContent()) has nothing left to show;
        // ShelfManager also drops it from `shelves` when that happens, so
        // this only guards against a stray reference someone still holds.
        guard let hostingView else { return }

        let screenFrame = screen(containing: point)?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        setContentSize(hostingView.fittingSize)
        let target = placement.origin(anchor: point, panelSize: frame.size, screenFrame: screenFrame)

        if isVisible {
            // Already on screen and being summoned again: slide to the new
            // spot rather than teleporting, which reads as a second shelf
            // appearing rather than this one moving.
            cancelFade()
            Motion.animate(Motion.appear) { _ in
                animator().setFrameOrigin(target)
            }
            orderFrontRegardless()
            return
        }

        setFrameOrigin(target)
        fadeIn()

        // orderFrontRegardless(), not NSApp.activate(): this panel is a
        // .nonactivatingPanel by design (so it never steals focus from the
        // app the user is currently in), and calling activate() here would
        // fight that — worse, doing so mid-drag cancels the drag session
        // that's in progress, right when the user is trying to drop a file.
        orderFrontRegardless()
    }

    // MARK: - Arriving and leaving

    /// True while a fade-out is in flight, so a shelf summoned again
    /// mid-dismissal comes back instead of finishing its disappearance.
    private var isFadingOut = false

    /// Brings the panel on screen: fades up from slightly small, so it reads
    /// as arriving rather than as having always been there.
    private func fadeIn() {
        cancelFade()
        alphaValue = 0
        let settled = frame

        if !Motion.isReduced {
            // Grown from the centre, so it doesn't appear to slide.
            let inset = NSSize(
                width: settled.width * (1 - Motion.appearScale) / 2,
                height: settled.height * (1 - Motion.appearScale) / 2
            )
            setFrame(settled.insetBy(dx: inset.width, dy: inset.height), display: false)
        }

        orderFrontRegardless()
        Motion.animate(Motion.appear) { _ in
            animator().alphaValue = 1
            animator().setFrame(settled, display: true)
        }
    }

    /// Takes the panel off screen, fading out first.
    ///
    /// Everything that used to call `orderOut(nil)` on a shelf goes through
    /// here — a shelf that vanishes between one frame and the next reads as a
    /// glitch, especially when it's dismissing itself because you clicked
    /// somewhere else.
    func hide() {
        guard isVisible else { return }
        guard !Motion.isReduced else {
            orderOut(nil)
            return
        }

        isFadingOut = true
        Motion.animate(Motion.appear, timing: .easeIn) { _ in
            animator().alphaValue = 0
        } completion: { [weak self] in
            guard let self, isFadingOut else { return }
            isFadingOut = false
            orderOut(nil)
            alphaValue = 1
        }
    }

    /// Stops a dismissal that hasn't finished, so summoning a shelf while it
    /// is fading out brings it straight back.
    private func cancelFade() {
        guard isFadingOut else { return }
        isFadingOut = false
        alphaValue = 1
    }

    /// Animates between the collapsed card and the expanded detail view.
    ///
    /// Anchors the top-left corner so the shelf grows down and to the right
    /// from where it already is, rather than appearing to jump, and re-clamps
    /// afterwards so expanding near an edge doesn't push it off screen.
    func animateResize(to contentSize: NSSize) {
        guard isVisible else {
            setContentSize(contentSize)
            return
        }

        let currentFrame = frame
        var target = NSRect(
            x: currentFrame.minX,
            y: currentFrame.maxY - contentSize.height,
            width: contentSize.width,
            height: contentSize.height
        )

        if let visibleFrame = screen?.visibleFrame {
            target.origin.x = min(target.origin.x, visibleFrame.maxX - contentSize.width - PanelPlacement.screenMargin)
            target.origin.x = max(target.origin.x, visibleFrame.minX + PanelPlacement.screenMargin)
            target.origin.y = max(target.origin.y, visibleFrame.minY + PanelPlacement.screenMargin)
            target.origin.y = min(target.origin.y, visibleFrame.maxY - contentSize.height - PanelPlacement.screenMargin)
        }

        Motion.animate(Motion.resize) { _ in
            animator().setFrame(target, display: true)
        }
    }

    /// Parks the shelf against an edge and slides it there.
    func dock(to edge: ShelfDock.Edge) {
        guard let visibleFrame = screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        let target = ShelfDock.dockedOrigin(
            edge: edge,
            panelSize: frame.size,
            currentOrigin: frame.origin,
            screenFrame: visibleFrame
        )
        animate(to: target)
    }

    /// Slides a docked shelf mostly off screen, leaving a strip to grab.
    func retract(to edge: ShelfDock.Edge) {
        guard let visibleFrame = screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        let target = ShelfDock.retractedOrigin(
            edge: edge,
            panelSize: frame.size,
            currentOrigin: frame.origin,
            screenFrame: visibleFrame
        )
        animate(to: target)
    }

    private func animate(to origin: NSPoint) {
        Motion.animate(Motion.dock) { _ in
            animator().setFrameOrigin(origin)
        }
    }

    /// The frame the shelf occupies while retracted, for hit-testing the
    /// pointer against the strip that's left showing.
    func retractedFrame(for edge: ShelfDock.Edge) -> NSRect? {
        guard let visibleFrame = screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return nil }
        let origin = ShelfDock.retractedOrigin(
            edge: edge,
            panelSize: frame.size,
            currentOrigin: frame.origin,
            screenFrame: visibleFrame
        )
        return NSRect(origin: origin, size: frame.size)
    }

    func toggleNearMouse() {
        if isVisible {
            hide()
        } else {
            show(anchor: NSEvent.mouseLocation, contextual: .beside)
        }
    }

    /// `NSScreen.main` is whichever screen owns the key window — usually not
    /// the one the cursor is on. Find the actual screen under the cursor so
    /// the panel doesn't pop up on the wrong display in a multi-monitor setup.
    private func screen(containing point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) }
    }

    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        true
    }

    /// AppKit routes the Escape key to `cancelOperation(_:)` on the key
    /// window's responder chain whenever nothing else (a text field being
    /// edited, etc.) consumes it first — this is the standard hook for
    /// "Esc closes this window", no extra key-event monitoring needed.
    override func cancelOperation(_ sender: Any?) {
        hide()
    }

    /// Space toggles Quick Look, matching Finder — but only once nothing
    /// else in the responder chain wants the key first. AppKit dispatches
    /// keyDown to the current first responder before it ever reaches the
    /// window's own override, so while the rename text field is being
    /// edited, Space still types a space rather than being hijacked here.
    override func keyDown(with event: NSEvent) {
        // AppKit dispatches keyDown to the first responder before it ever
        // reaches here, so while the rename field is being edited ⌘C and a
        // space still do what they do in a text field.
        if handleShelfCommand(event) {
            return
        }

        let spaceKeyCode: UInt16 = 49
        guard event.keyCode == spaceKeyCode else {
            super.keyDown(with: event)
            return
        }
        toggleQuickLook()
    }

    /// The shelf's own keyboard commands. Returns whether one was handled.
    ///
    /// Deliberately requires ⌘: an unmodified letter is something the user
    /// might be typing, and clearing a shelf by brushing a key would be
    /// unforgivable. Clear is ⌘⌫ rather than a bare Delete for the same
    /// reason.
    private func handleShelfCommand(_ event: NSEvent) -> Bool {
        guard let handler = keyCommandHandler, event.modifierFlags.contains(.command) else { return false }

        let deleteKeyCode: UInt16 = 51
        if event.keyCode == deleteKeyCode {
            handler.clearContents()
            return true
        }

        switch event.charactersIgnoringModifiers?.lowercased() {
        case "c":
            handler.copyContents()
            return true
        case "v":
            handler.pasteIntoShelf()
            return true
        default:
            return false
        }
    }

    private func toggleQuickLook() {
        guard let provider = quickLookProvider, !provider.quickLookURLs.isEmpty else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().orderOut(nil)
        } else {
            QLPreviewPanel.shared().makeKeyAndOrderFront(nil)
        }
    }

    // MARK: - Quick Look

    //
    // The first three are the QLPreviewPanelController protocol AppKit looks
    // for (via responds(to:), walking the responder chain) when the shared
    // panel becomes visible, to find out who controls it — NSResponder
    // itself declares them, hence `override` even though there's no default
    // behavior to call `super` for.

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        !(quickLookProvider?.quickLookURLs.isEmpty ?? true)
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
        panel.currentPreviewItemIndex = quickLookProvider?.quickLookSelectedIndex ?? 0
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        quickLookProvider?.quickLookURLs.count ?? 0
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        guard let urls = quickLookProvider?.quickLookURLs, urls.indices.contains(index) else { return nil }
        return urls[index] as NSURL
    }
}
