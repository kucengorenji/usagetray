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
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: item.icon)
                    .resizable().scaledToFit()
                    .frame(width: 64, height: 52)
                    .cornerRadius(5)
                    .frame(maxWidth: .infinity)

                if isHovered {
                    Button(action: callbacks.onDelete) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundColor(isSelected ? .white : .secondary)
                    }
                    .buttonStyle(ShelfControlStyle())
                    .help("Remove from shelf")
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

            Text(item.fileSizeDescription)
                .font(.system(size: 9))
                .foregroundColor(isSelected ? .white.opacity(0.8) : .secondary)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 8)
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
