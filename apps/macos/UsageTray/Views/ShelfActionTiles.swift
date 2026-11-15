import SwiftUI

/// An action the shelf offers as something to click in among its items,
/// the way Dropover does — "Paste Clipboard" after the last item, "Reveal
/// in Finder" beside a lone file — rather than only in a menu or behind a
/// shortcut. The shelf is mostly driven by the mouse.
///
/// Three shapes of the same button, one per place it sits: a tile in the
/// grid, a row in the list, and a pill in the empty collapsed card.
struct ShelfTileAction {
    let title: LocalizedStringKey
    let systemImage: String
    let help: LocalizedStringKey
    /// Asked when the button appears and when the pointer arrives; false
    /// dims it. It stays clickable — clicking says why nothing happened.
    var isAvailable: () -> Bool = { true }
    let perform: () -> Void

    static func paste(_ perform: @escaping () -> Void) -> ShelfTileAction {
        ShelfTileAction(
            title: "Paste Clipboard",
            systemImage: "doc.on.clipboard",
            help: "Add what's on the clipboard to this shelf (⌘V)",
            isAvailable: { ShelfPaste.isAvailable(on: .general) },
            perform: perform
        )
    }

    static func reveal(_ perform: @escaping () -> Void) -> ShelfTileAction {
        ShelfTileAction(
            title: "Reveal in Finder",
            systemImage: "arrowshape.turn.up.right.fill",
            help: "Show this file in Finder",
            perform: perform
        )
    }
}

enum ShelfPaste {
    /// Whether `pasteboard` holds anything a shelf can take: files, a link,
    /// text, a picture, or a promised file. Asks about types only, so it
    /// never makes another app produce data it promised.
    static func isAvailable(on pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(
            forClasses: [NSURL.self, NSString.self, NSImage.self, NSFilePromiseReceiver.self],
            options: nil
        )
    }
}

/// Keeps a button's idle look current. The clipboard, for one, sends no
/// notifications, so it is checked when the button appears and again when
/// the pointer arrives — which is always before a click.
private struct TileAvailability: ViewModifier {
    let isAvailable: () -> Bool
    let isHovered: Bool
    @State private var available = true

    /// There, but visibly idle.
    private static let idleOpacity = 0.4

    func body(content: Content) -> some View {
        content
            .opacity(available ? 1 : Self.idleOpacity)
            .onAppear(perform: refresh)
            .onChange(of: isHovered) { _ in refresh() }
    }

    private func refresh() {
        available = isAvailable()
    }
}

private extension View {
    func shelfTileChrome(_ action: ShelfTileAction, isHovered: Binding<Bool>) -> some View {
        buttonStyle(ShelfControlStyle())
            .shelfPointer(isHovered)
            .modifier(TileAvailability(isAvailable: action.isAvailable, isHovered: isHovered.wrappedValue))
            .help(action.help)
            .accessibilityLabel(action.title)
    }
}

/// The grid's version: a round glyph where an item has its thumbnail, so it
/// lines up with the tiles beside it but never reads as one of the items.
struct ShelfActionTile: View {
    let action: ShelfTileAction

    @State private var isHovered = false

    var body: some View {
        Button(action: action.perform) {
            VStack(spacing: 7) {
                Image(systemName: action.systemImage)
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 46, height: 46)
                    .background(Circle().fill(Color.primary.opacity(isHovered ? 0.16 : 0.09)))
                    // The same height as an item's thumbnail, so the label
                    // sits on the same line as the names next to it.
                    .frame(height: 74)

                Text(action.title)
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
        .shelfTileChrome(action, isHovered: $isHovered)
    }
}

/// The list's version, laid out like a row.
struct ShelfActionRow: View {
    let action: ShelfTileAction

    @State private var isHovered = false

    var body: some View {
        Button(action: action.perform) {
            HStack(spacing: 10) {
                Image(systemName: action.systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 28)
                Text(action.title)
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
        .shelfTileChrome(action, isHovered: $isHovered)
    }
}

/// The empty shelf's version, in the summary pill's place and style — an
/// empty shelf has nothing to summarise, and pasting is one of the two ways
/// to give it something.
struct ShelfActionPill: View {
    let action: ShelfTileAction

    @State private var isHovered = false

    var body: some View {
        Button(action: action.perform) {
            HStack(spacing: 5) {
                Image(systemName: action.systemImage)
                    .font(.system(size: 10, weight: .semibold))
                Text(action.title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(.primary.opacity(isHovered ? 0.9 : 0.6))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(ShelfInk.raised(isHovered ? 0.14 : 0.07)))
            .contentShape(Capsule())
            .animation(Motion.snappy, value: isHovered)
        }
        .shelfTileChrome(action, isHovered: $isHovered)
    }
}
