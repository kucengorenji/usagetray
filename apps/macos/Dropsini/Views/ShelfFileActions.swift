import AppKit
import SwiftUI

/// The shelf actions that act on a single item — converting it, copying it
/// somewhere, moving it out.
///
/// Split from `ShelfView`, which has a hard file-length limit and keeps
/// meeting it as the shelf gains behaviour. These share a shape the rest of
/// the view does not: each takes one item, each can fail, and several of
/// them touch the filesystem irreversibly — so their guards are worth
/// reading together rather than scattered through a view body.
extension ShelfView {
    /// Prompts for a destination folder and relocates the item's staged file
    /// there, then removes it from the shelf — it's been moved out, not just
    /// referenced. Only meaningful for `.file`/`.image` items.
    /// Lifts an item — or the whole selection, if this item is part of one —
    /// onto a shelf of its own. For splitting a pile that turned out to be
    /// two errands.
    ///
    /// A move rather than a copy, because that is what the menu item says.
    func convertImage(_ item: ShelfItem, to format: InstantActionsService.ImageFormat) {
        guard let converted = InstantActionsService.convert(item, to: format) else {
            showStatus("Couldn't convert that one", kind: .failure)
            return
        }
        store.add(ShelfItem(url: converted))
        showStatus("Converted to \(format.displayName)")
    }

    func resizeImage(_ item: ShelfItem, to preset: ImageResize) {
        switch ImageEditing.resize(item, to: preset) {
        case let .success(url):
            store.add(ShelfItem(url: url))
            let size = ImageDimensions.pixelSize(at: url).map(ImageDimensions.description(of:)) ?? preset.suffix
            showStatus("Resized to \(size)")
        case .failure(.alreadySmaller):
            showStatus("Already smaller than that", kind: .info)
        case .failure:
            showStatus("Couldn't resize that one", kind: .failure)
        }
    }

    /// The system's Markup editor, as a sheet on this shelf; the edited
    /// picture lands beside the original, which is left as it was.
    func markup(_ item: ShelfItem) {
        guard let url = item.resolvedURL,
              ImageMarkup.edit(url, in: shelf.panel, completion: { edited in
                  store.add(ShelfItem(url: edited))
                  showStatus("Added the marked-up copy")
              })
        else {
            showStatus("Markup isn't available for that one", kind: .failure)
            return
        }
    }

    /// One of the user's own commands, on the selection (or everything):
    /// files by path, links by address.
    func runCustomAction(_ action: CustomAction) {
        let paths = targetURLs.map { $0.isFileURL ? $0.path : $0.absoluteString }
        guard !paths.isEmpty else { return }
        showStatus("Running “\(action.name)”…", kind: .info)
        CustomActions.run(action, on: paths) { result in
            switch result {
            case let .success(printed):
                showStatus(printed.isEmpty ? "“\(action.name)” finished" : "\(printed)")
            case let .failure(.exited(status, message)):
                showStatus(message.isEmpty ? "“\(action.name)” failed (exit \(status))" : "\(message)", kind: .failure)
            case .failure(.timedOut):
                showStatus("“\(action.name)” took too long and was stopped", kind: .failure)
            case let .failure(.couldNotStart(reason)):
                showStatus("Couldn't run “\(action.name)”: \(reason)", kind: .failure)
            }
        }
    }

    func copyAsPlainText(_ item: ShelfItem) {
        guard let text = InstantActionsService.plainText(from: item) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showStatus("Copied as plain text")
    }

    func moveToNewShelf(_ item: ShelfItem) {
        let moving = shelf.selectedItemIDs.count > 1 && shelf.selectedItemIDs.contains(item.id)
            ? items.filter { shelf.selectedItemIDs.contains($0.id) }
            : [item]

        onMoveToNewShelf(moving)
    }

    func moveToFolder(_ item: ShelfItem) {
        guard item.type == .file || item.type == .image else { return }

        // The staged copy specifically, read from the *live* array entry —
        // never `resolvedURL`. That falls back to the original source while
        // the background copy is still running, so moving it would relocate
        // the user's own file out of its real location in Finder and then
        // drop the row, with nothing left pointing at where it went. Same
        // reasoning as ShelfStore.rename, which already guards this way.
        guard let sourceURL = items.first(where: { $0.id == item.id })?.stagedURL else {
            showStatus("Still copying — try again in a moment", kind: .info)
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Move Here"
        panel.message = "Choose a folder to move \"\(item.name)\" to"

        panel.begin { response in
            guard response == .OK, let destinationDir = panel.url else { return }

            let destination = Self.uniqueDestination(forFilename: sourceURL.lastPathComponent, in: destinationDir)
            do {
                try FileManager.default.moveItem(at: sourceURL, to: destination)
                store.remove(item)
                showStatus("Moved to \(destinationDir.lastPathComponent)")
            } catch {
                showStatus("Move failed: \(error.localizedDescription)", kind: .failure)
            }
        }
    }

    /// Kept as the name this file's callers already use; the rule itself
    /// lives with the other file operations now.
    static func uniqueDestination(forFilename filename: String, in directory: URL) -> URL {
        ShelfActionsService.uniqueDestination(forFilename: filename, in: directory)
    }
}

/// The shelf-wide actions — the ones the ⌄ menu runs over everything on the
/// shelf, or over the selection when there is one.
extension ShelfView {
    func copyTargetItems() {
        let target = targetItems
        guard !target.isEmpty else { return }
        InstantActionsService.shared.copyToPasteboard(items: target)
        showStatus("Copied \(target.count) \(actionTarget.noun.lowercased())")
    }

    func copyPaths() {
        let paths = ShelfActionsService.paths(of: targetURLs)
        guard !paths.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths, forType: .string)
        showStatus("Copied path")
    }

    /// AirDrop and Messages, which Dropover puts in the menu itself rather
    /// than behind the share sheet. Says so when the service can't take what
    /// is on the shelf, instead of appearing to do nothing.
    func send(via service: NSSharingService.Name, called name: String) {
        guard ShelfActionsService.share(targetURLs, via: service) else {
            showStatus("\(name) can't take these", kind: .failure)
            return
        }
    }

    /// Everything else the system offers, for the whole target rather than
    /// one item. Anchored to this shelf's own panel — it is a
    /// `.nonactivatingPanel`, so `NSApp.keyWindow` is usually nil and the
    /// picker had nothing to hang off.
    func shareTargetItems() {
        let urls = targetURLs
        let sharable: [Any] = urls.isEmpty ? targetItems.compactMap(\.textForDragOut) : urls
        guard !sharable.isEmpty, let anchor = shelf.panel?.contentView else { return }
        NSSharingServicePicker(items: sharable).show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    func getInfo() {
        guard ShelfActionsService.showInfo(for: targetURLs) else {
            showStatus("Finder wouldn't open Get Info", kind: .failure)
            return
        }
    }

    /// Into the Trash, where they can be fished back out — unlike the ✕,
    /// which deletes the staged copy outright.
    func moveToTrash() {
        let target = targetItems
        let trashed = ShelfActionsService.moveToTrash(target.compactMap(\.resolvedURL))
        guard trashed > 0 else {
            showStatus("Couldn't move those to the Trash", kind: .failure)
            return
        }
        for item in target {
            store.remove(item)
        }
        showStatus("Moved \(trashed) to the Trash")
    }

    func copyToFolder() {
        let urls = targetURLs
        guard !urls.isEmpty else { return }
        ShelfActionsService.chooseFolder(prompt: "Copy Here", message: "Choose a folder to copy \(urls.count) file(s) to") { folder in
            guard let folder else { return }
            let copied = ShelfActionsService.copy(urls, into: folder)
            showStatus(copied == urls.count ? "Copied to \(folder.lastPathComponent)" : "Copied \(copied) of \(urls.count)", kind: copied == urls.count ? .success : .failure)
        }
    }

    /// Moves the staged copies out and drops the rows — the files have left
    /// the shelf, which is what the menu item says.
    func moveTargetsToFolder() {
        let target = targetItems.filter { $0.resolvedURL != nil }
        guard !target.isEmpty else { return }
        ShelfActionsService.chooseFolder(prompt: "Move Here", message: "Choose a folder to move \(target.count) file(s) to") { folder in
            guard let folder else { return }
            var moved = 0
            for item in target {
                guard let url = item.stagedURL ?? item.url else { continue }
                guard ShelfActionsService.move([url], into: folder) == 1 else { continue }
                store.remove(item)
                moved += 1
            }
            showStatus(moved == target.count ? "Moved to \(folder.lastPathComponent)" : "Moved \(moved) of \(target.count)", kind: moved == target.count ? .success : .failure)
        }
    }

    /// One name for the whole selection, numbered — Dropover's "Batch
    /// Rename…". An `NSAlert` rather than a window of its own: it asks for
    /// exactly one thing, and it has to sit above a panel that is already
    /// floating over everything else.
    func batchRename() {
        let target = targetItems.filter { $0.type == .file || $0.type == .image }
        guard !target.isEmpty else { return }

        let alert = NSAlert()
        alert.messageText = target.count == 1 ? String(localized: "Rename 1 file") : String(localized: "Rename \(target.count) files")
        alert.informativeText = target.count == 1
            ? "The file keeps its extension."
            : "They are numbered in the order they sit on the shelf, and keep their extensions."
        alert.addButton(withTitle: String(localized: "Rename"))
        alert.addButton(withTitle: String(localized: "Cancel"))

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Name"
        field.stringValue = (target.first?.name as NSString?)?.deletingPathExtension ?? ""
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let names = BatchRename.names(base: field.stringValue, forFilesNamed: target.map(\.name))
        for (item, name) in zip(target, names) where name != item.name {
            store.rename(item, to: name)
        }
        showStatus(target.count == 1 ? "Renamed 1 file" : "Renamed \(target.count) files")
    }

    /// Dropover's "Dock to Edge": whichever edge the shelf is already
    /// nearest, rather than making you pick one.
    func dockToNearestEdge() {
        guard let panel = shelf.panel,
              let screenFrame = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        else {
            return
        }
        onSetDock(ShelfDock.nearestEdge(panelFrame: panel.cardFrame, screenFrame: screenFrame))
    }
}
