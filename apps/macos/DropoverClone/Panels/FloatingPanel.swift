import AppKit
import Quartz
import SwiftUI

/// Supplies the URLs (and current selection) a `FloatingPanel` should show
/// in Quick Look — implemented by `ManagedShelf`.
protocol QuickLookProviding: AnyObject {
    var quickLookURLs: [URL] { get }
    var quickLookSelectedIndex: Int { get }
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
        // A torn-down panel (see teardownContent()) has nothing left to show;
        // ShelfManager also drops it from `shelves` when that happens, so
        // this only guards against a stray reference someone still holds.
        guard let hostingView else { return }

        let mouseLoc = NSEvent.mouseLocation
        let screenFrame = screen(containing: mouseLoc)?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        setContentSize(hostingView.fittingSize)

        var targetX = mouseLoc.x - (frame.width / 2)
        var targetY = mouseLoc.y - frame.height - 20

        // Keep window within screen bounds
        targetX = max(screenFrame.minX + 10, min(targetX, screenFrame.maxX - frame.width - 10))
        targetY = max(screenFrame.minY + 10, min(targetY, screenFrame.maxY - frame.height - 10))

        setFrameOrigin(NSPoint(x: targetX, y: targetY))

        // orderFrontRegardless(), not NSApp.activate(): this panel is a
        // .nonactivatingPanel by design (so it never steals focus from the
        // app the user is currently in), and calling activate() here would
        // fight that — worse, doing so mid-drag cancels the drag session
        // that's in progress, right when the user is trying to drop a file.
        orderFrontRegardless()
    }

    func toggleNearMouse() {
        if isVisible {
            orderOut(nil)
        } else {
            showNearMouse()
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
        orderOut(nil)
    }

    /// Space toggles Quick Look, matching Finder — but only once nothing
    /// else in the responder chain wants the key first. AppKit dispatches
    /// keyDown to the current first responder before it ever reaches the
    /// window's own override, so while the rename text field is being
    /// edited, Space still types a space rather than being hijacked here.
    override func keyDown(with event: NSEvent) {
        let spaceKeyCode: UInt16 = 49
        guard event.keyCode == spaceKeyCode else {
            super.keyDown(with: event)
            return
        }
        toggleQuickLook()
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
