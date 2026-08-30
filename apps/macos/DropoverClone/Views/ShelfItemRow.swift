import SwiftUI

/// One item as a list row — the shelf's detail view in list mode.
///
/// Selection, the context menu and drag-out live in
/// `ShelfItemInteractions`, shared with `ShelfItemTile`; what's left here is
/// purely this layout and its own inline rename state.
struct ShelfItemRow: View {
    let item: ShelfItem
    let isSelected: Bool
    let callbacks: ShelfItemCallbacks

    @State private var isHovered = false
    @State private var isRenaming = false
    @State private var draftName = ""

    var body: some View {
        HStack(spacing: 10) {
            ShelfItemThumbnail(item: item, size: 28, cornerRadius: 4)

            VStack(alignment: .leading, spacing: 2) {
                if isRenaming {
                    TextField("Name", text: $draftName, onCommit: commitRename)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13, weight: .medium))
                } else {
                    Text(item.name)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .foregroundColor(isSelected ? .white : .primary)
                }

                Text(item.fileSizeDescription)
                    .font(.system(size: 10))
                    .foregroundColor(isSelected ? .white.opacity(0.8) : .secondary)
            }

            Spacer()

            if isHovered {
                HStack(spacing: 6) {
                    if item.isImageLike {
                        Button(action: runOCR) {
                            Image(systemName: "text.viewfinder")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(ShelfControlStyle())
                        .help("Extract Text (OCR)")
                    }

                    if let url = item.resolvedURL {
                        Button(action: { NSWorkspace.shared.open(url) }) {
                            Image(systemName: "arrow.up.forward.square")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(ShelfControlStyle())
                        .help("Open File")
                    }

                    // Always just this row — the context menu is the path
                    // for acting on a whole selection.
                    Button(action: callbacks.onDelete) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(ShelfControlStyle())
                    .help("Remove from shelf")
                }
                .foregroundColor(isSelected ? .white.opacity(0.9) : .secondary)
                // From the trailing edge, which is where they live — a fade
                // alone reads as them blinking on rather than sliding out.
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor : (isHovered ? Color.primary.opacity(0.09) : Color.primary.opacity(0.04)))
        )
        // Both states animate on the same spring, so moving the pointer
        // across a selected row doesn't hand off between two curves.
        .animation(Motion.snappy, value: isSelected)
        .animation(Motion.snappy, value: isHovered)
        .onHover { hovering in
            isHovered = hovering
        }
        .modifier(ShelfItemInteractions(item: item, callbacks: callbacks, beginRename: beginRename))
    }

    private func beginRename() {
        draftName = item.name
        isRenaming = true
    }

    private func commitRename() {
        isRenaming = false
        callbacks.onRename(draftName)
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
