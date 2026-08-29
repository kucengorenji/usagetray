import AppKit

/// The status item's right-click menu.
///
/// Split out of `AppDelegate` because it is the part that keeps growing: it
/// is the one surface that has to reflect everything else's current state —
/// which permissions are missing, which combo the hotkey actually holds, and
/// which shelves are open.
extension AppDelegate {
    /// Rebuilt each time it's shown, so the permission warning below
    /// reflects the current state rather than whatever was true at launch.
    ///
    /// Deliberately NOT assigned to `statusItem.menu` up front: doing so
    /// makes AppKit show the menu on every click and swallow
    /// `button.action`, so a plain left-click could never reach
    /// `statusBarButtonClicked`. We show it ourselves, only on right-click.
    func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        menu.addItem(NSMenuItem(title: "Dropover Clone v\(version)", action: nil, keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())

        // The one visible sign that the shake gesture is inert — without it,
        // dismissing the onboarding alert (which now never re-appears by
        // itself) would leave no hint that anything is missing.
        let missing = ShakePermission.missing
        if !missing.isEmpty {
            let item = NSMenuItem(title: "⚠️ Shake needs \(missing.map(\.displayName).joined(separator: " + "))…", action: #selector(openSettings), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
            menu.addItem(NSMenuItem.separator())
        }

        // Reads the combo that's actually registered — this used to say
        // "Opt + Space" no matter what the hotkey had been rebound to.
        let hotkeyTitle = GlobalHotkeyManager.shared.isRegistered
            ? "Show/Hide Shelf (\(HotkeyDescription.current))"
            : "Show/Hide Shelf — ⚠️ \(HotkeyDescription.current) is taken"
        menu.addItem(NSMenuItem(title: hotkeyTitle, action: #selector(toggleShelf), keyEquivalent: " "))
        menu.addItem(NSMenuItem(title: "Clear Shelf Items", action: #selector(clearShelfItems), keyEquivalent: ""))

        let fromClipboard = NSMenuItem(title: "New Shelf From Clipboard", action: #selector(newShelfFromClipboard), keyEquivalent: "")
        fromClipboard.target = self
        menu.addItem(fromClipboard)

        // Only offered when there is something to bring back — an item that
        // does nothing is worse than no item.
        if shelfManager.canReopenLastClosed {
            let reopen = NSMenuItem(title: "Reopen Last Closed Shelf", action: #selector(reopenLastClosedShelf), keyEquivalent: "")
            reopen.target = self
            menu.addItem(reopen)
        }

        if shelfManager.shelves.contains(where: { $0.panel?.isVisible ?? false }) {
            let closeAll = NSMenuItem(title: "Close All Shelves", action: #selector(closeAllShelves), keyEquivalent: "")
            closeAll.target = self
            menu.addItem(closeAll)
        }
        addShelfList(to: menu)
        menu.addItem(NSMenuItem.separator())
        // A keyboard command nobody can discover isn't one. These work while
        // a shelf has focus, and this is the only place that says so.
        let shortcuts = NSMenuItem(title: "While a shelf is focused: ⌘C copy · ⌘V paste · ⌘⌫ clear · Space preview · Esc close", action: nil, keyEquivalent: "")
        shortcuts.isEnabled = false
        shortcuts.attributedTitle = NSAttributedString(
            string: shortcuts.title,
            attributes: [.font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize)]
        )
        menu.addItem(shortcuts)
        menu.addItem(NSMenuItem.separator())

        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Quit Dropover Clone", action: #selector(quitApp), keyEquivalent: "q"))
        return menu
    }

    /// Every open shelf, so none of them can become unreachable.
    ///
    /// A pinned shelf is skipped by `summonShelf()` by design, and a shelf
    /// that isn't the most recent one isn't what the hotkey opens — between
    /// them, a shelf holding real files could end up with no gesture that
    /// brings it back. This is the way back, and it's also what tells the
    /// user their drop went *somewhere* rather than nowhere.
    private func addShelfList(to menu: NSMenu) {
        let shelves = shelfManager.shelves
        guard shelves.count > 1 || shelves.contains(where: { !$0.store.items.isEmpty }) else { return }

        menu.addItem(NSMenuItem.separator())
        let header = NSMenuItem(title: "Shelves", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        for shelf in shelves {
            let summary = shelf.store.items.isEmpty
                ? "empty"
                : ShelfItemSummary.title(for: shelf.store.items)
            let dot = shelf.colour.isTinted ? "\(shelf.colour.menuSymbol) " : "   "
            let item = NSMenuItem(title: "\(dot)\(shelf.name) — \(summary)", action: #selector(showShelf(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = shelf
            item.state = shelf === shelfManager.activeShelf ? .on : .off
            menu.addItem(item)
        }
    }
}
