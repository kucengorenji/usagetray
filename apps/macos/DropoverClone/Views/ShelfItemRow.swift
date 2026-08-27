import SwiftUI
import UniformTypeIdentifiers

/// How a click on a row should affect the shelf's selection — mirrors
/// Finder's Cmd/Shift-click conventions. See `ShelfView.handleSelection`.
enum SelectionAction {
    case replace
    case toggle
    case extendRange
}

struct ShelfItemRow: View {
    let item: ShelfItem
    let isSelected: Bool
    let onSelect: (SelectionAction) -> Void
    let onDelete: () -> Void
    /// Removes the whole current selection if this row is part of a
    /// multi-selection, or falls back to just this row otherwise — used by
    /// the context menu, which is the more deliberate, Finder-like path for
    /// acting on everything selected. The hover "x" stays single-row-only,
    /// for a quick, unambiguous "remove just this one".
    let onDeleteSelection: () -> Void
    let onRename: (String) -> Void
    let onMoveToFolder: () -> Void
    let onShare: () -> Void
    let onOCR: ((String) -> Void)?

    @State private var isHovered = false
    @State private var isRenaming = false
    @State private var draftName = ""

    var body: some View {
        HStack(spacing: 10) {
            // Icon / Thumbnail
            Image(nsImage: item.icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 28, height: 28)
                .cornerRadius(4)

            // Name & Subtitle
            VStack(alignment: .leading, spacing: 2) {
                if isRenaming {
                    TextField("Name", text: $draftName, onCommit: commitRename)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13, weight: .medium))
                } else {
                    Text(item.name)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .foregroundColor(.primary)
                }

                Text(item.fileSizeDescription)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }

            Spacer()

            // Quick Action Buttons on Hover
            if isHovered {
                HStack(spacing: 6) {
                    // OCR Button for Image items
                    if isImageLike {
                        Button(action: runOCR) {
                            Image(systemName: "text.viewfinder")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.plain)
                        .help("Extract Text (OCR)")
                    }

                    // Quick Look / Open Button
                    if let url = item.resolvedURL {
                        Button(action: { NSWorkspace.shared.open(url) }) {
                            Image(systemName: "arrow.up.forward.square")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.plain)
                        .help("Open File")
                    }

                    // Delete Button — always just this row (see onDeleteSelection above)
                    Button(action: onDelete) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundColor(.gray)
                    }
                    .buttonStyle(.plain)
                    .help("Remove from shelf")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isSelected ? Color.accentColor.opacity(0.18) : (isHovered ? Color.primary.opacity(0.08) : Color.primary.opacity(0.04)))
        .cornerRadius(8)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
        // Selecting a row tells Quick Look (Space) where to start, and
        // Cmd/Shift-click build a multi-selection Finder-style — see
        // ManagedShelf.selectedItemIDs / ShelfView.handleSelection.
        .onTapGesture {
            let modifiers = NSEvent.modifierFlags
            if modifiers.contains(.command) {
                onSelect(.toggle)
            } else if modifiers.contains(.shift) {
                onSelect(.extendRange)
            } else {
                onSelect(.replace)
            }
        }
        // Right-click / Control-click menu — these actions were previously
        // only reachable via the hover-only toolbar, which meant no keyboard
        // or right-click path to them at all.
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
            Button("Rename…") {
                draftName = item.name
                isRenaming = true
            }
            Button("Copy") {
                InstantActionsService.shared.copyToPasteboard(items: [item])
            }
            if item.type == .file || item.type == .image {
                Button("Move to Folder…", action: onMoveToFolder)
            }
            Button("Share…", action: onShare)
            Divider()
            Button("Remove from Shelf", role: .destructive, action: onDeleteSelection)
        }
        // Enable Drag-Out to Finder, Mail, Slack, Browser. Files and images
        // use NSItemProvider(contentsOf:) — a real file-backed
        // representation with its UTI inferred from the extension — rather
        // than wrapping a bare NSURL object, so destinations that expect an
        // actual file representation (not just a path reference) work
        // correctly. A plain NSURL provider is kept for .url (web link)
        // items, which aren't files at all.
        .onDrag { () -> NSItemProvider in
            if item.type == .file || item.type == .image, let url = item.resolvedURL, let provider = NSItemProvider(contentsOf: url) {
                return provider
            } else if let url = item.resolvedURL {
                return NSItemProvider(object: url as NSURL)
            } else if let text = item.textContent {
                return NSItemProvider(object: text as NSString)
            } else if let image = item.imageContent {
                return NSItemProvider(object: image)
            }
            // Every ShelfItem carries a url, textContent, or imageContent
            // (see ShelfItem's initializers), so this is unreachable in
            // practice. `.onDrag` has no way to cancel the drag it already
            // started by the time this closure runs, so rather than hand
            // back a truly empty NSItemProvider — which starts a drag
            // session with nothing representable, i.e. a silent no-op —
            // fall back to dragging the item's name.
            return NSItemProvider(object: item.name as NSString)
        }
    }

    /// True for actual image items, and for file items whose extension is a
    /// UTI conforming to `.image` — covers heic/tiff/webp/pdf-with-preview
    /// etc., not just the three hardcoded extensions the original check had.
    private var isImageLike: Bool {
        if item.type == .image {
            return true
        }
        guard let url = item.resolvedURL else { return false }
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image)
    }

    private func commitRename() {
        isRenaming = false
        onRename(draftName)
    }

    private func runOCR() {
        if let image = item.imageContent {
            InstantActionsService.shared.extractTextFromImage(image: image) { text in
                if let text = text {
                    onOCR?(text)
                }
            }
        } else if let url = item.resolvedURL, let image = NSImage(contentsOf: url) {
            InstantActionsService.shared.extractTextFromImage(image: image) { text in
                if let text = text {
                    onOCR?(text)
                }
            }
        }
    }
}
