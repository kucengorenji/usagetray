import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Dragging the whole shelf out — as the files themselves.
///
/// This used to hand over a single zip, because SwiftUI's `.onDrag` returns
/// exactly one `NSItemProvider` and a pile of files doesn't fit in one. The
/// archive then had to give every entry a distinct name, so a shelf of
/// screenshots (all staged as `image.png`) arrived renamed — and, before
/// that was fixed, arrived as a single file, because the colliding entries
/// overwrote each other. Both were consequences of bundling in the first
/// place. Dropover drags the files out as files, and so does this now:
/// AppKit's `beginDraggingSession(with:event:source:)` takes a list.
///
/// The zip is still one keypress away: hold ⌥ as the drag starts.
final class ShelfStackDragView: NSView, NSDraggingSource {
    /// Read when the drag starts, not when this view is made — the shelf's
    /// contents change under it.
    var itemsProvider: () -> [ShelfItem] = { [] }
    var shelfNameProvider: () -> String = { "Shelf" }
    var onDragStarted: () -> Void = {}

    /// How far the pointer has to travel before this is a drag rather than a
    /// click, matching the shelf's own click slop.
    private static let dragSlop: CGFloat = 4
    private static let dragImageSize = NSSize(width: 48, height: 48)

    private var mouseDownEvent: NSEvent?

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownEvent = nil
        super.mouseUp(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownEvent else { return }
        let travel = hypot(event.locationInWindow.x - start.locationInWindow.x, event.locationInWindow.y - start.locationInWindow.y)
        guard travel > Self.dragSlop else { return }

        let items = itemsProvider()
        guard !items.isEmpty else { return }
        mouseDownEvent = nil

        let wantsArchive = event.modifierFlags.contains(.option)
        let writers: [NSPasteboardWriting] = wantsArchive
            ? [ShelfItemDrag.archivePromise(for: items, shelfName: shelfNameProvider())].compactMap { $0 }
            : ShelfItemDrag.pasteboardWriters(for: items)
        guard !writers.isEmpty else { return }

        onDragStarted()
        beginDraggingSession(with: draggingItems(for: writers, items: items), event: start, source: self)
    }

    /// One dragging item per file, fanned out the way the pile on the card
    /// is, so what leaves looks like what was picked up.
    private func draggingItems(for writers: [NSPasteboardWriting], items: [ShelfItem]) -> [NSDraggingItem] {
        let centre = NSPoint(x: bounds.midX - Self.dragImageSize.width / 2, y: bounds.midY - Self.dragImageSize.height / 2)

        return writers.enumerated().map { index, writer in
            let draggingItem = NSDraggingItem(pasteboardWriter: writer)
            let offset = CGFloat(index) * 6
            let frame = NSRect(
                origin: NSPoint(x: centre.x + offset, y: centre.y - offset),
                size: Self.dragImageSize
            )
            // `items` and `writers` line up for a file drag and are a single
            // archive otherwise, so an index past the end just takes the
            // first item's icon.
            draggingItem.setDraggingFrame(frame, contents: items[min(index, items.count - 1)].icon)
            return draggingItem
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Copy, never move: this gesture takes the whole shelf somewhere, it
        // doesn't empty it. Removing items is what the ✕ and the actions menu
        // are for.
        switch context {
        case .outsideApplication: .copy
        default: .generic
        }
    }
}

/// Puts the drag source over the pile on the collapsed card.
struct ShelfStackDrag: NSViewRepresentable {
    let items: () -> [ShelfItem]
    let shelfName: () -> String
    let onDragStarted: () -> Void

    func makeNSView(context _: Context) -> ShelfStackDragView {
        let view = ShelfStackDragView()
        view.itemsProvider = items
        view.shelfNameProvider = shelfName
        view.onDragStarted = onDragStarted
        return view
    }

    func updateNSView(_ view: ShelfStackDragView, context _: Context) {
        view.itemsProvider = items
        view.shelfNameProvider = shelfName
        view.onDragStarted = onDragStarted
    }
}

extension ShelfItemDrag {
    /// What each item puts on the pasteboard when the shelf is dragged out.
    ///
    /// A file or image goes as its own file URL — the destination copies the
    /// real file, under the name it already has. Nothing is renamed and
    /// nothing is bundled.
    static func pasteboardWriters(for items: [ShelfItem]) -> [NSPasteboardWriting] {
        items.compactMap { item in
            switch item.type {
            case .file, .image:
                item.resolvedURL.map { $0 as NSURL }
            case .url:
                item.url.map { $0 as NSURL }
            case .text:
                item.textContent.map { $0 as NSString }
            }
        }
    }

    /// The whole shelf as one archive, written only if a destination asks
    /// for it — ⌥ while the drag starts.
    static func archivePromise(for items: [ShelfItem], shelfName: String) -> NSFilePromiseProvider? {
        let fileURLs = items.compactMap { $0.type == .url ? nil : $0.resolvedURL }
        guard !fileURLs.isEmpty else { return nil }

        let delegate = ShelfArchivePromiseDelegate(fileURLs: fileURLs, shelfName: shelfName)
        let provider = ShelfArchivePromiseProvider(fileType: UTType.zip.identifier, delegate: delegate)
        // The provider doesn't retain its delegate, and the drag outlives
        // this call.
        provider.retainedDelegate = delegate
        return provider
    }
}

/// Holds its delegate alive for the length of the drag.
final nonisolated class ShelfArchivePromiseProvider: NSFilePromiseProvider {
    var retainedDelegate: NSFilePromiseProviderDelegate?
}

/// Builds the archive when — and only when — the destination accepts the drop.
///
/// Nonisolated: AppKit calls it on `queue`, never on the main thread, and
/// everything it holds is immutable.
final nonisolated class ShelfArchivePromiseDelegate: NSObject, NSFilePromiseProviderDelegate {
    private let fileURLs: [URL]
    private let shelfName: String
    private let queue = OperationQueue()

    init(fileURLs: [URL], shelfName: String) {
        self.fileURLs = fileURLs
        self.shelfName = shelfName
    }

    func filePromiseProvider(_: NSFilePromiseProvider, fileNameForType _: String) -> String {
        "\(ShelfStagingService.sanitizedFilename(shelfName)).zip"
    }

    /// Off the main thread: compressing a shelf is a `zip` process this waits
    /// on, and the pointer is still down.
    func operationQueue(for _: NSFilePromiseProvider) -> OperationQueue {
        queue
    }

    func filePromiseProvider(_: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        do {
            let archive = try InstantActionsService.compressSync(fileURLs: fileURLs)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            try FileManager.default.copyItem(at: archive, to: url)
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }
}
