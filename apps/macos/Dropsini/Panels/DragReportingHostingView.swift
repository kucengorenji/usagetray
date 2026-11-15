import AppKit
import ObjectiveC
import SwiftUI

/// Receives how a drag that started inside a `DragReportingHostingView` ended.
protocol DragEndObserving: AnyObject {
    func dragSessionEnded(operation: NSDragOperation)
}

/// A shelf taking a drag of its own items: a reorder, not a drop.
protocol ShelfReorderHandling: AnyObject {
    /// Whether the drag in flight came out of this shelf.
    var isDraggingOwnItems: Bool { get }
    /// Where the drag is, in SwiftUI's top-left-origin coordinates — nil
    /// once it has left.
    func reorderHover(at point: CGPoint?)
    /// Lands the drag at `point`.
    func reorderDrop(at point: CGPoint)
}

/// A hosting view that reports how drags started inside it ended.
///
/// SwiftUI's `.onDrag` says when a drag starts and never how it ended — and
/// "move" on drag-out needs exactly that: an item dragged out and dropped
/// nowhere, or cancelled with Esc, used to be taken off the shelf anyway, its
/// file deleted. `NSHostingView` is the drag source and implements
/// `draggingSession(_:endedAt:operation:)`, but declares it `public`, not
/// `open`, so it can't be overridden. `DragEndReporting` adds it to this
/// subclass at runtime instead, calling SwiftUI's own implementation first.
final class DragReportingHostingView<Content: View>: NSHostingView<Content>, DragEndObserving {
    var onDragEnded: ((NSDragOperation) -> Void)?

    /// A drag is over the shelf, or has left it — drives the card's border.
    var onDropTargetChanged: ((Bool) -> Void)?
    /// Something was dropped. Handled here, in AppKit, rather than by
    /// SwiftUI's `.onDrop`: a drag from a browser or from Photos carries a
    /// *file promise*, and the `NSItemProvider`s SwiftUI hands over cannot
    /// claim one — the drop arrived, reported "Cannot load representation of
    /// type com.compuserve.gif", and nothing landed.
    var onDrop: ((NSPasteboard) -> Void)?
    /// Where a drag from outside is, in SwiftUI's top-left coordinates, as
    /// it moves — for a host with more than one place to drop on.
    var onDragMoved: ((CGPoint) -> Void)?
    /// Set by the shelf, so a drag of its own items reorders them instead of
    /// landing a second copy.
    weak var reorderHandler: ShelfReorderHandling?

    /// False if this system's `NSHostingView` has no drag-end method to
    /// extend — callers then keep their mouse-up fallback.
    let reportsDragEnd: Bool

    required init(rootView: Content) {
        reportsDragEnd = DragEndReporting.install(on: Self.self)
        super.init(rootView: rootView)
        // The shelf's window is sized by hand — `ManagedShelf.animateCard`
        // resizes it only where nothing can see it. Left to its default,
        // the hosting view also sizes the window from the content's ideal
        // size, and the two fought: a shelf changing size while open could
        // run AppKit out of layout passes ("more Layout Window passes than
        // there are views in the window").
        sizingOptions = []
        registerForDraggedTypes(Self.acceptedTypes)
    }

    /// Everything a shelf will take: real files, promised ones, pictures,
    /// links and text.
    private static var acceptedTypes: [NSPasteboard.PasteboardType] {
        var types = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        types += NSImage.imageTypes.map { NSPasteboard.PasteboardType($0) }
        types += [.fileURL, .URL, .string, .html, .tiff, .png]
        return types
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let reorder = reorderHandler, reorder.isDraggingOwnItems {
            reorder.reorderHover(at: swiftUIPoint(of: sender))
            return reorderOperation(for: sender)
        }
        onDropTargetChanged?(true)
        onDragMoved?(swiftUIPoint(of: sender))
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let reorder = reorderHandler, reorder.isDraggingOwnItems {
            reorder.reorderHover(at: swiftUIPoint(of: sender))
            return reorderOperation(for: sender)
        }
        onDragMoved?(swiftUIPoint(of: sender))
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDropTargetChanged?(false)
        reorderHandler?.reorderHover(at: nil)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onDropTargetChanged?(false)
        reorderHandler?.reorderHover(at: nil)
    }

    /// Moving within the shelf shows no badge, where a copy would show a
    /// green plus — but only if the source allows a move at all.
    private func reorderOperation(for sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingSourceOperationMask.contains(.move) ? .move : .copy
    }

    /// SwiftUI's `.global` space: this view's own coordinates, top-left.
    private func swiftUIPoint(of sender: NSDraggingInfo) -> CGPoint {
        let point = convert(sender.draggingLocation, from: nil)
        return isFlipped ? point : CGPoint(x: point.x, y: bounds.height - point.y)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDropTargetChanged?(false)
        if let reorder = reorderHandler, reorder.isDraggingOwnItems {
            reorder.reorderDrop(at: swiftUIPoint(of: sender))
            return true
        }
        guard let onDrop else { return false }
        onDrop(sender.draggingPasteboard)
        return true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("DragReportingHostingView is created in code only")
    }

    func dragSessionEnded(operation: NSDragOperation) {
        onDragEnded?(operation)
    }
}

/// Installs the drag-end method, once per concrete class. Not in the generic
/// class because a generic class can't have static stored properties.
enum DragEndReporting {
    private typealias EndedIMP = @convention(c) (AnyObject, Selector, NSDraggingSession, NSPoint, NSDragOperation) -> Void
    private typealias EndedBlock = @convention(block) (AnyObject, NSDraggingSession, NSPoint, NSDragOperation) -> Void

    static let selector = NSSelectorFromString("draggingSession:endedAtPoint:operation:")
    private static var installed: Set<ObjectIdentifier> = []

    static func install(on cls: AnyClass) -> Bool {
        if installed.contains(ObjectIdentifier(cls)) {
            return true
        }
        guard let superclass = class_getSuperclass(cls),
              let inherited = class_getInstanceMethod(superclass, selector)
        else {
            return false
        }

        let superIMP = unsafeBitCast(method_getImplementation(inherited), to: EndedIMP.self)
        let block: EndedBlock = { view, session, point, operation in
            superIMP(view, selector, session, point, operation)
            (view as? DragEndObserving)?.dragSessionEnded(operation: operation)
        }
        let added = class_addMethod(
            cls,
            selector,
            imp_implementationWithBlock(block),
            method_getTypeEncoding(inherited)
        )
        if added {
            installed.insert(ObjectIdentifier(cls))
        }
        return added
    }
}
