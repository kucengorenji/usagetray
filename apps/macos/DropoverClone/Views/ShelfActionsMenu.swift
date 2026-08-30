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
    @State private var isHovered = false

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
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        // Outside the Menu, both of them.
        //
        // A borderless-button Menu lays its label out itself, so a circle
        // drawn inside the label never appears — which is what left this
        // control with no border, and with nothing giving it a size, no
        // alignment with the close button opposite. And a Menu's label never
        // sees .onHover either, because AppKit is doing the tracking.
        .shelfCircleChrome(isHovered: isHovered)
        .shelfPointer($isHovered)
        .help("Shelf actions")
    }
}
