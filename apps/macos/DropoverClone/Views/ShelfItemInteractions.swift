import SwiftUI
import UniformTypeIdentifiers

/// How a click on an item should affect the shelf's selection — mirrors
/// Finder's Cmd/Shift-click conventions. See `ShelfView.handleSelection`.
enum SelectionAction {
    case replace
    case toggle
    case extendRange
}

/// Everything an item's view can ask the shelf to do.
///
/// Bundled into one value because there are now two views of the same item —
/// the list row and the grid tile — and threading eight separate closures
/// through both was how they'd drift apart.
struct ShelfItemCallbacks {
    let onSelect: (SelectionAction) -> Void
    /// Just this item, whatever else is selected — the hover ✕.
    let onDelete: () -> Void
    /// The whole selection if this item is part of one — the context menu.
    let onDeleteSelection: () -> Void
    let onRename: (String) -> Void
    let onMoveToFolder: () -> Void
    /// Lifts this item onto a shelf of its own — for splitting a collection
    /// that turned out to be two errands.
    let onMoveToNewShelf: () -> Void
    let onShare: () -> Void
    let onOCR: ((String) -> Void)?
    /// Converts an image item to another format, adding the result to the
    /// shelf beside the original.
    let onConvertImage: (InstantActionsService.ImageFormat) -> Void
    /// Copies a text item with its invisible passengers stripped.
    let onCopyAsPlainText: () -> Void
    /// Fired when a drag out of the shelf begins, so the shelf can decide
    /// whether to get out of the way.
    let onDragStarted: () -> Void
}

/// The tap, context menu and drag-out behaviour shared by every
/// representation of a shelf item.
struct ShelfItemInteractions: ViewModifier {
    let item: ShelfItem
    let callbacks: ShelfItemCallbacks
    /// Puts the host view into its own inline rename state.
    let beginRename: () -> Void

    func body(content: Content) -> some View {
        content
            // Selecting an item tells Quick Look (Space) where to start, and
            // Cmd/Shift-click build a multi-selection Finder-style — see
            // ManagedShelf.selectedItemIDs / ShelfView.handleSelection.
            .onTapGesture {
                let modifiers = NSEvent.modifierFlags
                if modifiers.contains(.command) {
                    callbacks.onSelect(.toggle)
                } else if modifiers.contains(.shift) {
                    callbacks.onSelect(.extendRange)
                } else {
                    callbacks.onSelect(.replace)
                }
            }
            .contextMenu {
                if let url = item.resolvedURL {
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    Button("Open") {
                        NSWorkspace.shared.open(url)
                    }
                    Divider()
                }
                Button("Rename…", action: beginRename)
                Button("Copy") {
                    InstantActionsService.shared.copyToPasteboard(items: [item])
                }

                // Grouped the way Dropover groups them — what you can do to
                // this *kind* of thing, rather than one flat list that grows
                // until nobody reads it.
                if item.type == .text {
                    Button("Copy as Plain Text", action: callbacks.onCopyAsPlainText)
                }
                if item.isImageLike {
                    Menu("Convert Image To") {
                        ForEach(InstantActionsService.ImageFormat.allCases) { format in
                            Button(format.displayName) {
                                callbacks.onConvertImage(format)
                            }
                        }
                    }
                }
                if item.type == .file || item.type == .image {
                    Button("Move to Folder…", action: callbacks.onMoveToFolder)
                }
                Button("Move to New Shelf", action: callbacks.onMoveToNewShelf)
                Button("Share…", action: callbacks.onShare)
                Divider()
                Button("Remove from Shelf", role: .destructive, action: callbacks.onDeleteSelection)
            }
            .onDrag {
                callbacks.onDragStarted()
                // Read at the moment the drag begins, which is the only point
                // the modifier is meaningful — by the drop it may be released.
                ShelfItemDrag.pendingOperation = DragOutOperation.current()
                return ShelfItemDrag.provider(for: item)
            }
    }
}

/// Whether dragging an item out copies it or moves it.
///
/// Dropover keeps both as first-class file operations rather than a
/// preference alone. The modifier is read when the drag *starts*: by the time
/// it is dropped the key may already be released, and the destination app
/// gets no say either way.
enum DragOutOperation: String, CaseIterable, Identifiable {
    case copy
    case move

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .copy: "Copy — the item stays on the shelf"
        case .move: "Move — the item leaves the shelf"
        }
    }

    /// The default, plus the modifier that inverts it for one drag: ⌘ asks
    /// for the opposite of whatever the preference says, matching how ⌥ and
    /// ⌘ work in Finder.
    static func current(
        default preference: DragOutOperation = AppPreferences.dragOutOperation,
        modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags
    ) -> DragOutOperation {
        guard modifiers.contains(.command) else { return preference }
        return preference == .copy ? .move : .copy
    }
}

enum ShelfItemDrag {
    /// What the drag now in flight should do when it lands. Set as the drag
    /// starts; read by the shelf once the mouse comes back up.
    static var pendingOperation: DragOutOperation = .copy

    /// Enables drag-out to Finder, Mail, Slack, a browser. Files and images
    /// use `NSItemProvider(contentsOf:)` — a real file-backed representation
    /// with its UTI inferred from the extension — rather than wrapping a
    /// bare `NSURL`, so destinations that expect an actual file
    /// representation (not just a path reference) work correctly. A plain
    /// `NSURL` provider is kept for `.url` (web link) items, which aren't
    /// files at all.
    static func provider(for item: ShelfItem) -> NSItemProvider {
        if item.type == .file || item.type == .image, let url = item.resolvedURL, let provider = NSItemProvider(contentsOf: url) {
            return provider
        }
        if let url = item.resolvedURL {
            return NSItemProvider(object: url as NSURL)
        }
        if let text = item.textContent {
            return NSItemProvider(object: text as NSString)
        }
        if let image = item.imageContent {
            return NSItemProvider(object: image)
        }
        // Every ShelfItem carries a url, textContent, or imageContent (see
        // ShelfItem's initializers), so this is unreachable in practice.
        // `.onDrag` has no way to cancel the drag it already started by the
        // time this runs, so rather than hand back a truly empty
        // NSItemProvider — a drag session with nothing representable, i.e. a
        // silent no-op — fall back to dragging the item's name.
        return NSItemProvider(object: item.name as NSString)
    }

    /// Dragging the shelf itself bundles every item into a zip on demand —
    /// the practical equivalent of "drag the whole shelf at once" without
    /// needing a multi-item-drag rewrite of the item views.
    /// `registerFileRepresentation`'s load handler runs lazily (and off the
    /// main thread), only once the destination actually accepts the drop, so
    /// starting the drag never blocks on building the archive.
    static func zipProvider(for items: [ShelfItem], shelfName: String) -> NSItemProvider {
        // A shelf holding only text and links has no files to archive, and
        // zipping it failed with "No file items to compress" *after* the drop
        // had already been accepted — the destination got an error instead of
        // anything droppable. Hand over the text itself, which is what
        // dragging a pile of snippets somewhere should do anyway.
        let fileURLs = items.compactMap { $0.type == .url ? nil : $0.resolvedURL }
        if fileURLs.isEmpty {
            let text = items.compactMap(\.textForDragOut).joined(separator: "\n")
            return NSItemProvider(object: (text.isEmpty ? shelfName : text) as NSString)
        }

        let provider = NSItemProvider()
        provider.suggestedName = "\(shelfName).zip"
        provider.registerFileRepresentation(forTypeIdentifier: UTType.zip.identifier, fileOptions: [], visibility: .all) { completion in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let fileURLs = items.compactMap { $0.type == .url ? nil : $0.resolvedURL }
                    guard !fileURLs.isEmpty else {
                        throw NSError(domain: "DropoverClone", code: 400, userInfo: [NSLocalizedDescriptionKey: "No file items to compress"])
                    }
                    try completion(InstantActionsService.compressSync(fileURLs: fileURLs), false, nil)
                } catch {
                    completion(nil, false, error)
                }
            }
            return nil
        }
        return provider
    }
}

/// True for actual image items, and for file items whose extension is a UTI
/// conforming to `.image` — covers heic/tiff/webp etc., not just a handful of
/// hardcoded extensions.
extension ShelfItem {
    var isImageLike: Bool {
        if type == .image {
            return true
        }
        guard let url = resolvedURL, let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image)
    }
}
