import AppKit

/// The closed notch's input: a window exactly over the notch that takes
/// hover, clicks and drags while the panel above it lets everything through.
///
/// Sized to the notch and nothing more — the same reasoning as the old
/// drop-to-notch target. On a notched Mac that area is opaque hardware where
/// a click can't land anyway, so covering it costs the menu bar nothing; on
/// a display without a notch it is the simulated notch, which is ours.
final class NotchSensorView: NSView {
    var onHover: ((Bool) -> Void)?
    /// An accessibility press: open straight away.
    var onClick: (() -> Void)?
    var onPress: (() -> Void)?
    /// The button came up: over the notch, or after sliding off it.
    var onRelease: ((_ inside: Bool) -> Void)?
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
        onPress?()
    }

    override func mouseUp(with event: NSEvent) {
        onRelease?(bounds.contains(convert(event.locationInWindow, from: nil)))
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
