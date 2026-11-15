import AppKit

extension AppDelegate {
    /// The notch is the app's home (`docs/roadmap/v1-notch.md`). Switched
    /// off, the notch falls back to what it was in 5.0: a drop target that
    /// opens a shelf.
    func startNotch() {
        tray.onMoveToNewShelf = { [weak self] items in
            guard let self else { return }
            let shelf = shelfManager.createShelf()
            for item in items {
                shelf.store.add(item)
            }
            shelfManager.markActive(shelf)
            shelf.panel.show(anchor: NSEvent.mouseLocation, contextual: .beside)
        }
        NotchDropTarget.shared.onDrop = { [weak self] items, anchor in
            self?.presentDroppedItems(items, at: anchor)
        }
        NotchDropTarget.shared.start()
        if NotchPreferences.isEnabled {
            notch.start()
        }
    }
}
