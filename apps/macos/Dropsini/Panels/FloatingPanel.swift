import AppKit
import Quartz
import SwiftUI

/// Supplies the URLs (and current selection) a `FloatingPanel` should show
/// in Quick Look — implemented by `ManagedShelf`.
protocol QuickLookProviding: AnyObject {
    var quickLookURLs: [URL] { get }
    var quickLookSelectedIndex: Int { get }
    /// Keeps the shelf's own selection on whatever the preview moved to, so
    /// closing it leaves you where you were looking.
    func selectPreviewItem(at index: Int)
}

/// The keyboard commands a shelf answers while its panel is focused.
///
/// Dropover registers the same set per shelf — copy, paste, clear, close —
/// and they are the ones that need no pointer at all once a shelf is up.
protocol ShelfKeyCommandHandling: AnyObject {
    func copyContents()
    func pasteIntoShelf()
    func clearContents()
    /// ← and → step through what is on the shelf, the way they do in Finder.
    func moveSelection(by offset: Int)
    /// ⌘A, as in every other list on the Mac.
    func selectAll()
}

/// QLPreviewPanelDataSource/Delegate conformance and its @objc members have
/// to live in the class body, not an extension: Swift disallows @objc members
/// (and @objc-protocol conformances) in extensions of a generic class.
class FloatingPanel<Content: View>: NSPanel, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    /// Optional, and separate from NSWindow's own `contentView`, on purpose:
    /// `teardownContent()` needs to release *this* strong reference too. Nil-ing
    /// just `self.contentView` wouldn't be enough — this field would still hold
    /// the SwiftUI view tree (and whatever it observes) alive on its own.
    private var hostingView: DragReportingHostingView<Content>?

    /// How a drag started inside this panel ended — see
    /// `DragReportingHostingView`.
    var onDragEnded: ((NSDragOperation) -> Void)? {
        get { hostingView?.onDragEnded }
        set { hostingView?.onDragEnded = newValue }
    }

    /// A drag is over this panel's card, or has left it.
    var onDropTargetChanged: ((Bool) -> Void)? {
        get { hostingView?.onDropTargetChanged }
        set { hostingView?.onDropTargetChanged = newValue }
    }

    /// Something was dropped on this panel — see `DragReportingHostingView`
    /// for why the shelf takes its drops through AppKit.
    var onDrop: ((NSPasteboard) -> Void)? {
        get { hostingView?.onDrop }
        set { hostingView?.onDrop = newValue }
    }

    var reorderHandler: ShelfReorderHandling? {
        get { hostingView?.reorderHandler }
        set { hostingView?.reorderHandler = newValue }
    }

    /// Whether `onDragEnded` will ever be called on this system.
    var reportsDragEnd: Bool {
        hostingView?.reportsDragEnd ?? false
    }

    /// Set by whoever owns this panel (see `ShelfManager`) so spacebar can
    /// preview whatever that shelf currently holds.
    weak var quickLookProvider: QuickLookProviding?
    /// The shelf this panel belongs to, for its keyboard commands.
    weak var keyCommandHandler: ShelfKeyCommandHandling?

    /// `size` is explicit rather than measured.
    ///
    /// The panel used to take `hostingView.fittingSize`, which meant the
    /// window chased whatever SwiftUI happened to want — and once the card
    /// started filling its window instead of declaring a size, there was
    /// nothing left to measure. Being told the size also removes a layout
    /// pass from every single show.
    init(contentView: Content, size: NSSize) {
        let hosting = DragReportingHostingView(rootView: contentView)
        hostingView = hosting

        super.init(
            contentRect: NSRect(origin: .zero, size: size),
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
        // Off deliberately. AppKit recomputes a window's shadow from its
        // alpha mask, and for a borderless transparent window it redoes that
        // on every frame of any animation — which is what made resizing and
        // fading visibly stutter. The shelf draws its own shadow in SwiftUI
        // instead, into the margin `ShelfMetrics.shadowPadding` reserves:
        // cheaper, and animatable, which an AppKit window shadow is not.
        hasShadow = false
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

        // Inside a plain container, not as the window's content view itself.
        // A hosting view that *is* a window's content view resizes the window
        // to its content whenever an animated transaction changes it
        // (`NSHostingView.updateAnimatedWindowSize`) — so a shelf being
        // swept clear stretched its window 1600pt down, ran AppKit out of
        // layout passes and crashed, and every animated change fought the
        // window sizes `ManagedShelf.animateCard` sets by hand.
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        self.contentView = container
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

        // Placement decides where the *card* goes; the window is larger by
        // the transparent margin around it, so its origin sits back by that
        // much on each side.
        let target = windowOrigin(forCardPlacedBy: placement, anchor: point, screenFrame: screenFrame)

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

    /// Told when the panel comes on screen, so the content can play its
    /// arrival.
    var onArrive: (() -> Void)?

    /// Brings the panel on screen: fades up while the card grows from
    /// slightly small, so it reads as arriving rather than as having always
    /// been there.
    ///
    /// The growth is the SwiftUI card's (see `ShelfView`), not this
    /// window's: shrinking and regrowing the window made the content lay
    /// itself out again at every size on the way up.
    private func fadeIn() {
        cancelFade()
        alphaValue = 0
        onArrive?()
        orderFrontRegardless()
        Motion.animate(Motion.appear) { _ in
            animator().alphaValue = 1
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
        Motion.animate(Motion.appear, timing: CAMediaTimingFunction(name: .easeIn)) { _ in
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

    /// The visible card's frame — the window minus its transparent margin.
    /// This is what placement, docking and hit-testing all mean when they
    /// say "the shelf".
    var cardFrame: NSRect {
        frame.insetBy(dx: ShelfMetrics.shadowPadding, dy: ShelfMetrics.shadowPadding)
    }

    private func windowOrigin(forCardPlacedBy placement: PanelPlacement, anchor: NSPoint, screenFrame: NSRect) -> NSPoint {
        let padding = ShelfMetrics.shadowPadding
        let cardSize = NSSize(width: frame.width - padding * 2, height: frame.height - padding * 2)
        let cardOrigin = placement.origin(anchor: anchor, panelSize: cardSize, screenFrame: screenFrame)
        return NSPoint(x: cardOrigin.x - padding, y: cardOrigin.y - padding)
    }

    /// Where a card of `size` goes when the shelf changes size: anchored at
    /// the current card's **top centre**, so it widens evenly and grows
    /// downward rather than walking across the screen, then pulled back on
    /// screen if that would push it off an edge.
    func cardRect(ofSize size: NSSize, growingFrom card: NSRect) -> NSRect {
        var target = NSRect(x: card.midX - size.width / 2, y: card.maxY - size.height, width: size.width, height: size.height)
        if let visible = screen?.visibleFrame {
            let margin = PanelPlacement.screenMargin
            target.origin.x = min(target.origin.x, visible.maxX - size.width - margin)
            target.origin.x = max(target.origin.x, visible.minX + margin)
            target.origin.y = max(target.origin.y, visible.minY + margin)
            target.origin.y = min(target.origin.y, visible.maxY - size.height - margin)
        }
        return target
    }

    /// The window that holds a card at `card` (screen coordinates), margin
    /// included.
    static func windowFrame(holdingCard card: NSRect) -> NSRect {
        card.insetBy(dx: -ShelfMetrics.shadowPadding, dy: -ShelfMetrics.shadowPadding)
    }

    /// Moves the window without anything on screen appearing to move: the
    /// frame change and whatever `relayout` does to the SwiftUI content land
    /// in the same screen update, so the card is never drawn for one frame
    /// at its old place in the new window.
    func setFrameInvisibly(_ frame: NSRect, relayout: () -> Void) {
        disableScreenUpdatesUntilFlush()
        relayout()
        setFrame(frame, display: true)
        hostingView?.layoutSubtreeIfNeeded()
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

        // ← and → step through the shelf. Quick Look does this itself when it
        // is the key window; this panel is non-activating, so the arrows
        // arrive here instead — and when no preview is open they move the
        // selection, which is what they do on a Finder window.
        if handleArrowKeys(event) {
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
        case "a":
            handler.selectAll()
            return true
        default:
            return false
        }
    }

    /// ← and → step through the shelf — moving the preview when one is open,
    /// and the selection when it isn't. Returns whether the key was used.
    private func handleArrowKeys(_ event: NSEvent) -> Bool {
        let leftArrow: UInt16 = 123
        let rightArrow: UInt16 = 124
        guard event.keyCode == leftArrow || event.keyCode == rightArrow else { return false }
        let offset = event.keyCode == rightArrow ? 1 : -1

        if isPreviewing, let panel = QLPreviewPanel.shared(), let count = quickLookProvider?.quickLookURLs.count {
            let index = QuickLookNavigation.index(from: panel.currentPreviewItemIndex, offset: offset, count: count)
            panel.currentPreviewItemIndex = index
            // The shelf follows the preview, so closing it doesn't jump back
            // to whatever was selected when it opened.
            quickLookProvider?.selectPreviewItem(at: index)
            return true
        }

        keyCommandHandler?.moveSelection(by: offset)
        return true
    }

    private var isPreviewing: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    /// Opens the preview if it isn't already up — what the actions menu's
    /// Quick Look calls, since a menu item that toggled would close the
    /// panel it just asked for.
    func showQuickLook() {
        guard let provider = quickLookProvider, !provider.quickLookURLs.isEmpty else { return }
        makeKeyAndOrderFront(nil)
        QLPreviewPanel.shared().makeKeyAndOrderFront(nil)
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

    //
    // QuickLook declares these nonisolated, but AppKit only ever calls them
    // on the main thread, from the responder chain.

    override nonisolated func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { !(quickLookProvider?.quickLookURLs.isEmpty ?? true) }
    }

    override nonisolated func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
            panel.currentPreviewItemIndex = quickLookProvider?.quickLookSelectedIndex ?? 0
        }
    }

    override nonisolated func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        quickLookProvider?.quickLookURLs.count ?? 0
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        guard let urls = quickLookProvider?.quickLookURLs, urls.indices.contains(index) else { return nil }
        return urls[index] as NSURL
    }
}
