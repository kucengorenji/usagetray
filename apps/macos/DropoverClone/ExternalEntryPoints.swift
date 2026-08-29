import AppKit

/// Everything that reaches a shelf from outside the app: the Services menu,
/// the `dropoverclone://` URL scheme, and the Shortcuts actions.
///
/// Split out of `AppDelegate`, which has a hard file-length limit and keeps
/// meeting it as routes are added. These four share a shape — someone else
/// asks for a shelf, and the answer has to be the same one the pointer would
/// have got.
extension AppDelegate {
    // MARK: - Reached from outside the app

    /// Used by the Shortcuts actions, which deliberately don't decide for
    /// themselves which shelf to use — that rule already has one answer.
    func addItemsFromIntent(_ items: [ShelfItem]) {
        let shelf = shelfManager.shelfForDrop()
        for item in items {
            shelf.store.add(item)
        }
        shelfManager.markActive(shelf)
        shelf.panel.show(anchor: NSEvent.mouseLocation, contextual: .beside)
    }

    /// The files on the shelf last used, for the "get files" action.
    func currentShelfFileURLs() -> [URL] {
        (shelfManager.shelfToReopen?.store.items ?? []).compactMap(\.resolvedURL)
    }

    /// The Services menu entry: "Add to Dropover Clone", available anywhere
    /// a file or a piece of text can be selected.
    @objc func addToShelf(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        ShelfDropLoader.loadItems(from: pasteboard) { [weak self] items in
            guard let self, !items.isEmpty else { return }
            let shelf = shelfManager.shelfForDrop()
            for item in items {
                shelf.store.add(item)
            }
            shelfManager.markActive(shelf)
            shelf.panel.show(anchor: NSEvent.mouseLocation, contextual: .beside)
        }
    }

    /// `dropoverclone://` URLs, so a script or a launcher can open a shelf.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            switch ExternalRequest.Action.from(url) {
            case .clipboard:
                newShelfFromClipboard()
            case .shelf:
                showSummonedShelf()
            case .reopen:
                reopenLastClosedShelf()
            case nil:
                Log.app.warning("Unrecognised URL: \(url.absoluteString, privacy: .public)")
            }
        }
    }
}
