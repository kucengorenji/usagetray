import AppKit

/// A view that accepts a drag of anything the shelf can stage and hands the
/// staged items back.
///
/// Used for the two "drop somewhere that isn't a shelf" targets Dropover
/// has — the menu bar icon and the notch — which both create a brand new
/// shelf from whatever was dropped. Drawing is left entirely to the host via
/// `onHighlightChange`: the menu bar button highlights itself, and the notch
/// is opaque hardware, so its indicator has to live in a separate window
/// just below it.
final class DropTargetView: NSView {
    /// Called on the main queue with the staged items — never empty.
    var onDrop: (([ShelfItem]) -> Void)?
    /// Whether this target currently accepts drops; both targets are
    /// individually switchable in Settings.
    var isEnabled: () -> Bool = { true }
    var onHighlightChange: ((Bool) -> Void)?

    private var isHighlighted = false {
        didSet {
            guard isHighlighted != oldValue else { return }
            onHighlightChange?(isHighlighted)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Promised files included: a picture dragged out of a browser or
        // Photos has no bytes until they are claimed, and a target that
        // doesn't say it takes promises never sees the drag at all.
        registerForDraggedTypes(Self.acceptedTypes)
    }

    /// Everything a shelf can stage, promised files included.
    static var acceptedTypes: [NSPasteboard.PasteboardType] {
        var types = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        types += NSImage.imageTypes.map { NSPasteboard.PasteboardType($0) }
        types += [.fileURL, .URL, .string, .html, .tiff, .png]
        return types
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("DropTargetView is created in code only")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard isEnabled() else { return [] }
        isHighlighted = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isHighlighted = false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        isHighlighted = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isHighlighted = false
        guard isEnabled() else { return false }

        ShelfDropLoader.loadItems(from: sender.draggingPasteboard) { [weak self] items in
            guard !items.isEmpty else { return }
            self?.onDrop?(items)
        }
        return true
    }
}
