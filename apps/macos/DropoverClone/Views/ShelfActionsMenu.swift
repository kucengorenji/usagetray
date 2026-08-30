import SwiftUI

/// The shelf-wide actions, gathered behind the header's ⌄ button.
///
/// Dropover keeps a shelf's own controls to two round buttons — close and
/// this menu — rather than the row of icons this app used to line up in its
/// header. Everything that was in that row lives here now.
struct ShelfActions {
    let onRenameShelf: () -> Void
    let onSetColour: (ShelfColour) -> Void
    let onSetDock: (ShelfDock.Edge?) -> Void
    let onCopyAll: () -> Void
    let onCompress: () -> Void
    let onClear: () -> Void
    let onClose: () -> Void
}

struct ShelfActionsMenu: View {
    @ObservedObject var shelf: ManagedShelf
    let hasItems: Bool
    let actions: ShelfActions

    var body: some View {
        Menu {
            // Pinning excludes this shelf from shake/hotkey reuse, so a
            // subsequent shake opens a fresh shelf instead of fighting over
            // this one — that's what lets more than one shelf exist at once.
            Button(shelf.isPinned ? "Unpin Shelf" : "Pin Shelf") {
                shelf.isPinned.toggle()
            }
            Button("Rename Shelf…", action: actions.onRenameShelf)

            // A colour is the only thing about a shelf you can read from
            // across the screen, which is what makes several open at once
            // manageable.
            Menu("Colour") {
                ForEach(ShelfColour.allCases) { colour in
                    Button {
                        actions.onSetColour(colour)
                    } label: {
                        Text(shelf.colour == colour ? "✓ \(colour.displayName)" : colour.displayName)
                    }
                }
            }

            // Parking a shelf against the side of the screen: out of the
            // way, still droppable, one nudge from coming back.
            Menu("Dock") {
                Button(shelf.dockedEdge == .left ? "✓ Left edge" : "Left edge") {
                    actions.onSetDock(.left)
                }
                Button(shelf.dockedEdge == .right ? "✓ Right edge" : "Right edge") {
                    actions.onSetDock(.right)
                }
                if shelf.dockedEdge != nil {
                    Divider()
                    Button("Undock", action: { actions.onSetDock(nil) })
                }
            }

            if hasItems {
                Divider()
                Button("Copy All", action: actions.onCopyAll)
                Button("Compress to ZIP", action: actions.onCompress)
                Button("Clear Items", role: .destructive, action: actions.onClear)
            }

            Divider()
            Button("Close Shelf", action: actions.onClose)
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.primary.opacity(0.62))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: ShelfMetrics.circleButtonDiameter, height: ShelfMetrics.circleButtonDiameter)
        // The circle goes *outside* the Menu, not on its label: a
        // borderless-button Menu lays its label out itself and the
        // background drawn inside it never appears.
        .background(
            Circle()
                .fill(Color.black.opacity(0.22))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
        )
        .contentShape(Circle())
        // Last, so it wraps the whole control — circle included.
        //
        // It sat directly after `.menuStyle` at first, which put it *inside*
        // the frame and the background: the chevron grew and brightened
        // while the disc behind it stayed exactly where it was, so the icon
        // appeared to change shape on hover rather than the button
        // responding. Modifiers wrap rather than set properties, so where
        // one goes in the chain is what it applies to.
        .shelfControlHover()
        .help("Shelf actions")
    }
}
