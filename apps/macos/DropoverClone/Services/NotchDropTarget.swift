import AppKit

/// Where the notch is, as pure geometry so the rules are testable without a
/// notched display attached.
enum NotchGeometry {
    /// Used when macOS reports a top safe-area inset (i.e. there *is* a
    /// notch) but not the auxiliary areas either side of it. Roughly the
    /// physical notch width on the 14"/16" MacBook Pro.
    static let fallbackNotchWidth: CGFloat = 200

    /// The notch's rect in screen coordinates, or nil on a screen without
    /// one. Derived from the gap between the two menu bar areas macOS
    /// reports either side of the camera housing.
    static func notchRect(screenFrame: NSRect, safeAreaTop: CGFloat, leftArea: NSRect?, rightArea: NSRect?) -> NSRect? {
        guard safeAreaTop > 0 else { return nil }

        let bottom = screenFrame.maxY - safeAreaTop

        if let leftArea, let rightArea, rightArea.minX > leftArea.maxX {
            return NSRect(x: leftArea.maxX, y: bottom, width: rightArea.minX - leftArea.maxX, height: safeAreaTop)
        }

        return NSRect(
            x: screenFrame.midX - (fallbackNotchWidth / 2),
            y: bottom,
            width: fallbackNotchWidth,
            height: safeAreaTop
        )
    }

    static func notchRect(for screen: NSScreen) -> NSRect? {
        notchRect(
            screenFrame: screen.frame,
            safeAreaTop: screen.safeAreaInsets.top,
            leftArea: screen.auxiliaryTopLeftArea,
            rightArea: screen.auxiliaryTopRightArea
        )
    }

    /// The first screen that has a notch, if any.
    static var notchedScreen: NSScreen? {
        NSScreen.screens.first { notchRect(for: $0) != nil }
    }
}

/// Dropover's "drop to notch": a transparent window sitting exactly over the
/// notch that turns whatever is dropped on it into a new shelf.
///
/// Sized to the notch and nothing more. Extending it a little further down
/// would make it easier to hit and would let the highlight be drawn in the
/// window itself, but that area is live menu bar — and this window sits
/// above `.mainMenu` level, so it would swallow clicks on real menus. The
/// notch itself is opaque hardware where a click can't land anyway, so
/// covering only that is free. The trade-off is that a highlight drawn in
/// this window would be invisible, hence the separate indicator window just
/// below it, which only exists while a drag is actually over the target.
final class NotchDropTarget {
    static let shared = NotchDropTarget()

    /// Called with the staged items and the point the new shelf should hang
    /// from (just under the notch).
    var onDrop: (([ShelfItem], NSPoint) -> Void)?

    private var dropWindow: NSWindow?
    private var highlightWindow: NSWindow?

    private static let indicatorHeight: CGFloat = 6
    private static let indicatorInset: CGFloat = 14
    private static let indicatorGap: CGFloat = 6

    /// Builds the target and keeps it in step with the display setup —
    /// plugging in an external monitor, closing the lid, or changing
    /// resolution all move (or remove) the notch.
    func start() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        refresh()
    }

    /// Rebuilds the window from the current screens and preferences. Safe to
    /// call any time — Settings calls it when the toggle changes.
    func refresh() {
        teardown()

        guard AppPreferences.dropToNotchEnabled else { return }
        guard let screen = NotchGeometry.notchedScreen, let notch = NotchGeometry.notchRect(for: screen) else {
            Log.app.info("No notched screen — drop-to-notch target not installed.")
            return
        }

        let dropView = DropTargetView(frame: NSRect(origin: .zero, size: notch.size))
        dropView.isEnabled = { AppPreferences.dropToNotchEnabled }
        dropView.onHighlightChange = { [weak self] highlighted in
            self?.setIndicatorVisible(highlighted)
        }
        dropView.onDrop = { [weak self] items in
            self?.onDrop?(items, NSPoint(x: notch.midX, y: notch.minY))
        }

        dropWindow = makeOverlayWindow(frame: notch, contentView: dropView, ignoresMouseEvents: false)
        highlightWindow = makeOverlayWindow(
            frame: indicatorFrame(below: notch),
            contentView: makeIndicatorView(),
            ignoresMouseEvents: true
        )
        highlightWindow?.orderOut(nil)

        Log.app.info("Drop-to-notch target installed at \(NSStringFromRect(notch), privacy: .public).")
    }

    func teardown() {
        dropWindow?.orderOut(nil)
        highlightWindow?.orderOut(nil)
        dropWindow = nil
        highlightWindow = nil
    }

    @objc private func screenParametersChanged() {
        refresh()
    }

    /// The indicator under the notch fades rather than blinking. It appears
    /// while a drag is already in flight, and something that pops into
    /// existence under the cursor mid-drag reads as a glitch.
    private func setIndicatorVisible(_ visible: Bool) {
        guard let highlightWindow else { return }

        guard !Motion.isReduced else {
            if visible {
                highlightWindow.orderFrontRegardless()
            } else {
                highlightWindow.orderOut(nil)
            }
            return
        }

        if visible {
            highlightWindow.alphaValue = 0
            highlightWindow.orderFrontRegardless()
            Motion.animate(Motion.appear) { _ in
                highlightWindow.animator().alphaValue = 1
            }
        } else {
            Motion.animate(Motion.appear, timing: CAMediaTimingFunction(name: .easeIn)) { _ in
                highlightWindow.animator().alphaValue = 0
            } completion: {
                highlightWindow.orderOut(nil)
            }
        }
    }

    private func indicatorFrame(below notch: NSRect) -> NSRect {
        NSRect(
            x: notch.minX + Self.indicatorInset,
            y: notch.minY - Self.indicatorGap - Self.indicatorHeight,
            width: notch.width - (Self.indicatorInset * 2),
            height: Self.indicatorHeight
        )
    }

    private func makeIndicatorView() -> NSView {
        let view = NSView(frame: .zero)
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        view.layer?.cornerRadius = Self.indicatorHeight / 2
        return view
    }

    /// `.statusBar` level puts these above the menu bar (`.mainMenu`), which
    /// is what lets them sit over the notch at all.
    private func makeOverlayWindow(frame: NSRect, contentView: NSView, ignoresMouseEvents: Bool) -> NSWindow {
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = .statusBar
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = ignoresMouseEvents
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.contentView = contentView
        window.setFrame(frame, display: false)
        window.orderFrontRegardless()
        return window
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}
