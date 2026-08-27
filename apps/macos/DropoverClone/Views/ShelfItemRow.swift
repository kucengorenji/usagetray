import SwiftUI
import UniformTypeIdentifiers

struct ShelfItemRow: View {
    let item: ShelfItem
    let isSelected: Bool
    let onSelect: () -> Void
    let onDelete: () -> Void
    let onOCR: ((String) -> Void)?

    @State private var isHovered = false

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
                Text(item.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .foregroundColor(.primary)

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

                    // Delete Button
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
        // Selecting a row is what tells Quick Look (Space) where to start —
        // see ManagedShelf.quickLookSelectedIndex.
        .onTapGesture(perform: onSelect)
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
            Button("Copy") {
                InstantActionsService.shared.copyToPasteboard(items: [item])
            }
            Divider()
            Button("Remove from Shelf", role: .destructive, action: onDelete)
        }
        // Enable Drag-Out to Finder, Mail, Slack, Browser
        .onDrag {
            if let url = item.resolvedURL {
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
