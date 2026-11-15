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
    /// A smaller copy of an image item, beside the original.
    var onResizeImage: (ImageResize) -> Void = { _ in }
    /// Annotates an image item in the system's Markup editor.
    var onMarkup: () -> Void = {}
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
                    if ImageMarkup.isAvailable, item.resolvedURL?.isFileURL == true {
                        Button("Markup…", action: callbacks.onMarkup)
                    }
                    Menu("Resize Image") {
                        ForEach(ImageResize.presets) { preset in
                            Button(preset.displayName) {
                                callbacks.onResizeImage(preset)
                            }
                        }
                    }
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
        case .copy: String(localized: "Copy — the item stays on the shelf")
        case .move: String(localized: "Move — the item leaves the shelf")
        }
    }

    /// For a segmented control, where the consequence goes underneath.
    var shortName: String {
        switch self {
        case .copy: String(localized: "Copy")
        case .move: String(localized: "Move")
        }
    }

    var consequence: String {
        switch self {
        case .copy: String(localized: "The item stays on the shelf, ready to drag somewhere else too.")
        case .move: String(localized: "The item leaves the shelf once it has been dropped somewhere.")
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

    /// Which shelf the drag now in flight came out of, and what it is
    /// carrying — so that shelf can tell a reorder from a drop. Nil for a
    /// drag of the whole pile, and once the drag has ended.
    static var origin: (shelfID: UUID, itemIDs: [ShelfItem.ID])?

    /// Enables drag-out to Finder, Mail, Slack, a browser. Files and images
    /// use `NSItemProvider(contentsOf:)` — a real file-backed representation
    /// with its UTI inferred from the extension — rather than wrapping a
    /// bare `NSURL`, so destinations that expect an actual file
    /// representation (not just a path reference) work correctly. A plain
    /// `NSURL` provider is kept for `.url` (web link) items, which aren't
    /// files at all.
    static func provider(for item: ShelfItem) -> NSItemProvider {
        if item.type == .file || item.type == .image, let url = item.resolvedURL, let provider = NSItemProvider(contentsOf: url) {
            // Said out loud rather than left to be inferred. A destination
            // that takes the file as a promise — Finder, and our own shelves
            // — names it from this; without it macOS invents one from the
            // type, which is where "PNG image.png" came from instead of the
            // name the shelf was showing.
            provider.suggestedName = item.name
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

/// Extract Text and Open — the buttons an item shows on hover, the same in
/// the grid as in the list. The grid used to offer only ✕, so the quickest
/// way to OCR a picture depended on which view the shelf was in.
struct ShelfItemQuickButtons: View {
    let item: ShelfItem
    let callbacks: ShelfItemCallbacks
    let size: CGFloat

    var body: some View {
        if item.isImageLike {
            Button(action: runOCR) {
                Image(systemName: "text.viewfinder")
                    .font(.system(size: size))
            }
            .buttonStyle(ShelfControlStyle())
            .help("Extract Text (OCR)")
            .accessibilityLabel("Extract Text")
        }

        if let url = item.resolvedURL {
            Button(action: { NSWorkspace.shared.open(url) }) {
                Image(systemName: "arrow.up.forward.square")
                    .font(.system(size: size))
            }
            .buttonStyle(ShelfControlStyle())
            .help("Open File")
            .accessibilityLabel("Open")
        }
    }

    private func runOCR() {
        let image = item.imageContent ?? item.resolvedURL.flatMap { NSImage(contentsOf: $0) }
        guard let image else { return }
        InstantActionsService.shared.extractTextFromImage(image: image) { text in
            if let text {
                callbacks.onOCR?(text)
            }
        }
    }
}
