import SwiftUI

/// One item as a grid tile — the shelf's detail view in grid mode, and what
/// Dropover shows by default: a thumbnail with its name and size underneath,
/// the whole cell filling with the accent colour when selected.
///
/// Shares every interaction with `ShelfItemRow` through
/// `ShelfItemInteractions`; only the layout differs.
struct ShelfItemTile: View {
    let item: ShelfItem
    let isSelected: Bool
    let callbacks: ShelfItemCallbacks

    @State private var isHovered = false
    @State private var isRenaming = false
    @State private var draftName = ""

    var body: some View {
        VStack(spacing: 7) {
            ZStack(alignment: .top) {
                // Larger, and a page rather than a square: the grid is where
                // you identify what you dropped, and 52pt was too small to
                // read a document by. Portrait matches what most of these
                // actually are.
                ShelfItemThumbnail(item: item, width: 74, height: 74, cornerRadius: 5, keepsShape: true)
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                    .frame(maxWidth: .infinity)

                if isHovered {
                    HStack(spacing: 4) {
                        VStack(spacing: 5) {
                            ShelfItemQuickButtons(item: item, callbacks: callbacks, size: 12)
                        }
                        Spacer()
                        Button(action: callbacks.onDelete) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                        }
                        .buttonStyle(ShelfControlStyle())
                        .help("Remove from shelf")
                        .accessibilityLabel("Remove from Shelf")
                    }
                    .foregroundColor(isSelected ? .white : .secondary)
                    .transition(.opacity)
                }
            }

            if isRenaming {
                TextField("Name", text: $draftName, onCommit: commitRename)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .multilineTextAlignment(.center)
            } else {
                Text(item.name)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundColor(isSelected ? .white : .primary)
            }

            Text(item.detailDescription)
                .font(.system(size: 9.5))
                .lineLimit(1)
                .foregroundColor(isSelected ? .white.opacity(0.8) : .secondary)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Color.accentColor : (isHovered ? Color.primary.opacity(0.07) : Color.clear))
        )
        .onHover { hovering in
            withAnimation(Motion.control) {
                isHovered = hovering
            }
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
}
