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
            showStatus("Couldn't convert that one")
            return
        }
        store.add(ShelfItem(url: converted))
        showStatus("Converted to \(format.displayName)")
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
            showStatus("Still copying — try again in a moment")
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
                showStatus("Move failed: \(error.localizedDescription)")
            }
        }
    }

    static func uniqueDestination(forFilename filename: String, in directory: URL) -> URL {
        var candidate = directory.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }

        let ext = candidate.pathExtension
        let base = candidate.deletingPathExtension().lastPathComponent
        var suffix = 2
        repeat {
            let name = ext.isEmpty ? "\(base) \(suffix)" : "\(base) \(suffix).\(ext)"
            candidate = directory.appendingPathComponent(name)
            suffix += 1
        } while FileManager.default.fileExists(atPath: candidate.path)
        return candidate
    }
}
