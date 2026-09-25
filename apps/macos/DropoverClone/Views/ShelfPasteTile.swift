import SwiftUI

/// "Paste Clipboard" as something to click, not only ⌘V or a line in the
/// actions menu — the shelf is mostly driven by the mouse, and Dropover puts
/// its own actions in the grid as tiles of their own.
///
/// Three shapes of the same button, one per place it sits: a tile at the end
/// of the grid, a row at the end of the list, and a pill in the empty
/// collapsed card.
enum ShelfPaste {
    static let title = "Paste Clipboard"
    static let systemImage = "doc.on.clipboard"
    static let help = "Add what's on the clipboard to this shelf (⌘V)"

    /// Whether `pasteboard` holds anything a shelf can take: files, a link,
    /// text, a picture, or a promised file. Asks about types only, so it
    /// never makes another app produce data it promised.
    static func isAvailable(on pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(
            forClasses: [NSURL.self, NSString.self, NSImage.self, NSFilePromiseReceiver.self],
            options: nil
        )
    }

    /// How a paste button looks with nothing to paste: there, and still
    /// clickable — clicking says why nothing happened — but visibly idle.
    static let idleOpacity = 0.4
}

/// Keeps a paste button's idle look current. The clipboard sends no
/// notifications, so it is checked when the button appears and again when
/// the pointer arrives — which is always before a click.
private struct PasteAvailability: ViewModifier {
    @Binding var isHovered: Bool
    @State private var isAvailable = true

    func body(content: Content) -> some View {
        content
            .opacity(isAvailable ? 1 : ShelfPaste.idleOpacity)
            .onAppear(perform: refresh)
            .onChange(of: isHovered) { _ in refresh() }
    }

    private func refresh() {
        isAvailable = ShelfPaste.isAvailable(on: .general)
    }
}

private extension View {
    func pasteAvailability(isHovered: Binding<Bool>) -> some View {
        modifier(PasteAvailability(isHovered: isHovered))
    }
}

/// The grid's version: a round glyph where an item has its thumbnail, so it
/// lines up with the tiles beside it but never reads as one of the items.
struct ShelfPasteTile: View {
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: ShelfPaste.systemImage)
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 46, height: 46)
                    .background(Circle().fill(Color.primary.opacity(isHovered ? 0.16 : 0.09)))
                    // The same height as an item's thumbnail, so the label
                    // sits on the same line as the names next to it.
                    .frame(height: 74)

                Text(ShelfPaste.title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(.primary.opacity(isHovered ? 0.9 : 0.65))
            .padding(.vertical, 12)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .animation(Motion.snappy, value: isHovered)
        }
        .buttonStyle(ShelfControlStyle())
        .shelfPointer($isHovered)
        .pasteAvailability(isHovered: $isHovered)
        .help(ShelfPaste.help)
    }
}

/// The list's version, laid out like a row.
struct ShelfPasteRow: View {
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: ShelfPaste.systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 28)
                Text(ShelfPaste.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Spacer()
            }
            .foregroundColor(.primary.opacity(isHovered ? 0.9 : 0.65))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(isHovered ? 0.18 : 0.1), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            )
            .contentShape(Rectangle())
            .animation(Motion.snappy, value: isHovered)
        }
        .buttonStyle(ShelfControlStyle())
        .shelfPointer($isHovered)
        .pasteAvailability(isHovered: $isHovered)
        .help(ShelfPaste.help)
    }
}

/// The empty shelf's version, in the summary pill's place and style — an
/// empty shelf has nothing to summarise, and pasting is one of the two ways
/// to give it something.
struct ShelfPastePill: View {
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: ShelfPaste.systemImage)
                    .font(.system(size: 10, weight: .semibold))
                Text(ShelfPaste.title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(.primary.opacity(isHovered ? 0.9 : 0.6))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color.white.opacity(isHovered ? 0.14 : 0.07)))
            .contentShape(Capsule())
            .animation(Motion.snappy, value: isHovered)
        }
        .buttonStyle(ShelfControlStyle())
        .shelfPointer($isHovered)
        .pasteAvailability(isHovered: $isHovered)
        .help(ShelfPaste.help)
    }
}
