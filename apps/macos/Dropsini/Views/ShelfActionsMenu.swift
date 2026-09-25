import AppKit
import SwiftUI

/// The shelf-wide actions, gathered behind the header's ⌄ button.
///
/// Ordered the way Dropover orders them, because the order is the design:
/// what you do with the files first (open, show, preview), then where you
/// send them (AirDrop, Messages, share), then what you do to them (copy,
/// move, the rest), and only then the shelf's own controls. Everything that
/// used to be a row of icons in the header lives here.
struct ShelfActions {
    // What the files themselves can do.
    var applicationsThatOpenItems: () -> [URL] = { [] }
    var onOpenWith: (URL) -> Void = { _ in }
    var onOpen: () -> Void = {}
    var onReveal: () -> Void = {}
    var onQuickLook: () -> Void = {}

    // Where they can be sent.
    var onAirDrop: () -> Void = {}
    var onMessages: () -> Void = {}
    var onShare: () -> Void = {}

    // What can be done to them.
    var onAddFromClipboard: () -> Void = {}
    var onCopyAll: () -> Void = {}
    var onCopyTo: () -> Void = {}
    var onMoveTo: () -> Void = {}
    var onCompress: () -> Void = {}
    var onBatchRename: () -> Void = {}
    var onCopyPath: () -> Void = {}
    var onGetInfo: () -> Void = {}
    var onMoveToTrash: () -> Void = {}
    /// The user's own commands, from Settings → Automation.
    var customActions: () -> [CustomAction] = { CustomActions.all }
    var onRunCustomAction: (CustomAction) -> Void = { _ in }

    // The shelf itself.
    var onRenameShelf: () -> Void = {}
    var onSetColour: (ShelfColour) -> Void = { _ in }
    var onSetDock: (ShelfDock.Edge?) -> Void = { _ in }
    var onDockToNearestEdge: () -> Void = {}
    var onClear: () -> Void = {}
    var onSettings: () -> Void = {}
    var onClose: () -> Void = {}
}

/// What the actions will act on — the selection if there is one, everything
/// otherwise. The menu says which, the way Dropover's "Copy 4 Files" does,
/// so nothing acts on more than you expected.
struct ShelfActionTarget {
    var count: Int = 0
    /// False once anything on the shelf is a snippet or a link, which is
    /// what decides between "Files" and "Items" — and what hides the
    /// actions that need a file to act on.
    var areAllFiles: Bool = false

    var isEmpty: Bool {
        count < 1
    }

    var noun: String {
        areAllFiles
            ? (count == 1 ? String(localized: "File") : String(localized: "Files"))
            : (count == 1 ? String(localized: "Item") : String(localized: "Items"))
    }
}

struct ShelfActionsMenu: View {
    @State private var isHovered = false

    @ObservedObject var shelf: ManagedShelf
    let target: ShelfActionTarget
    let actions: ShelfActions

    /// Enough to find the app you meant without turning the menu into a list
    /// of every app that has ever claimed a JPEG.
    private static let applicationLimit = 8

    var body: some View {
        Menu {
            fileActions
            sendActions
            editActions
            shelfActions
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
        .accessibilityLabel("Shelf actions")
    }

    @ViewBuilder
    private var fileActions: some View {
        if target.areAllFiles, !target.isEmpty {
            Menu("Open With") {
                ForEach(actions.applicationsThatOpenItems().prefix(Self.applicationLimit), id: \.self) { application in
                    Button(application.deletingPathExtension().lastPathComponent) {
                        actions.onOpenWith(application)
                    }
                }
                Divider()
                Button("Default Application", action: actions.onOpen)
            }
            Button("Show in Finder", action: actions.onReveal)
        }
        if !target.isEmpty {
            Button("Quick Look", action: actions.onQuickLook)
            Divider()
        }
    }

    @ViewBuilder
    private var sendActions: some View {
        if target.areAllFiles, !target.isEmpty {
            Button("AirDrop", action: actions.onAirDrop)
            Button("Messages", action: actions.onMessages)
        }
        if !target.isEmpty {
            Button("Share…", action: actions.onShare)
            Divider()
        }
    }

    @ViewBuilder
    private var editActions: some View {
        Button("Add From Clipboard", action: actions.onAddFromClipboard)
        if !target.isEmpty {
            Button("Copy \(target.count) \(target.noun)", action: actions.onCopyAll)
        }
        if target.areAllFiles, !target.isEmpty {
            Button("Copy to…", action: actions.onCopyTo)
            Button("Move to…", action: actions.onMoveTo)

            // The long tail, one level down — the same bargain Dropover's
            // "All Actions" makes: the menu stays readable, and nothing is
            // more than one step further away.
            Menu("All Actions") {
                Button("Create ZIP Archive…", action: actions.onCompress)
                Button("Batch Rename…", action: actions.onBatchRename)
                Button("Copy Path", action: actions.onCopyPath)
                Button("Get Info", action: actions.onGetInfo)
                Divider()
                Button("Move to Trash", role: .destructive, action: actions.onMoveToTrash)
            }
        }
        if !target.isEmpty {
            let custom = actions.customActions()
            if !custom.isEmpty {
                Menu("Custom Actions") {
                    ForEach(custom) { action in
                        Button(action.name) { actions.onRunCustomAction(action) }
                    }
                }
            }
        }
        Divider()
    }

    @ViewBuilder
    private var shelfActions: some View {
        if !target.isEmpty {
            Button("Clear Shelf", role: .destructive, action: actions.onClear)
        }

        // Parking a shelf against the side of the screen: out of the way,
        // still droppable, one nudge from coming back.
        Menu("Dock to Edge") {
            Button("Nearest Edge", action: actions.onDockToNearestEdge)
            Divider()
            Button(shelf.dockedEdge == .left ? "✓ Left Edge" : "Left Edge") {
                actions.onSetDock(.left)
            }
            Button(shelf.dockedEdge == .right ? "✓ Right Edge" : "Right Edge") {
                actions.onSetDock(.right)
            }
            if shelf.dockedEdge != nil {
                Divider()
                Button("Undock") {
                    actions.onSetDock(nil)
                }
            }
        }

        Menu("This Shelf") {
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
        }

        Button("Settings…", action: actions.onSettings)
        Divider()
        Button("Close Shelf", action: actions.onClose)
    }
}
