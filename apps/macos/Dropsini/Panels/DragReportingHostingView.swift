import AppKit
import ObjectiveC
import SwiftUI

/// Receives how a drag that started inside a `DragReportingHostingView` ended.
protocol DragEndObserving: AnyObject {
    func dragSessionEnded(operation: NSDragOperation)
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

    /// False if this system's `NSHostingView` has no drag-end method to
    /// extend — callers then keep their mouse-up fallback.
    let reportsDragEnd: Bool

    required init(rootView: Content) {
        reportsDragEnd = DragEndReporting.install(on: Self.self)
        super.init(rootView: rootView)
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
        onDropTargetChanged?(true)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDropTargetChanged?(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onDropTargetChanged?(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDropTargetChanged?(false)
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
