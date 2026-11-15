import AppKit
@preconcurrency import UsageTrayCore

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
        menu.addItem(NSMenuItem(title: String(localized: "UsageTray v\(version)"), action: nil, keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        addUsageSection(to: menu)

        // The one visible sign that the shake gesture is inert — without it,
        // dismissing the onboarding alert (which now never re-appears by
        // itself) would leave no hint that anything is missing.
        let missing = ShakePermission.missing
        if !missing.isEmpty {
            let needed = missing.map(\.displayName).joined(separator: " + ")
            let item = NSMenuItem(title: String(localized: "⚠️ Shake needs \(needed)…"), action: #selector(openSettings), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
            menu.addItem(NSMenuItem.separator())
        }

        // Reads the combo that's actually registered — this used to say
        // "Opt + Space" no matter what the hotkey had been rebound to.
        let hotkeyTitle = GlobalHotkeyManager.shared.isRegistered
            ? String(localized: "Show/Hide Shelf (\(HotkeyDescription.current))")
            : String(localized: "Show/Hide Shelf — ⚠️ \(HotkeyDescription.current) is taken")
        menu.addItem(NSMenuItem(title: hotkeyTitle, action: #selector(toggleShelf), keyEquivalent: " "))
        menu.addItem(NSMenuItem(title: String(localized: "Clear Shelf Items"), action: #selector(clearShelfItems), keyEquivalent: ""))

        let fromClipboard = NSMenuItem(title: String(localized: "New Shelf From Clipboard"), action: #selector(newShelfFromClipboard), keyEquivalent: "")
        fromClipboard.target = self
        menu.addItem(fromClipboard)

        // Only offered when there is something to bring back — an item that
        // does nothing is worse than no item.
        if shelfManager.canReopenLastClosed {
            let reopen = NSMenuItem(title: String(localized: "Reopen Last Closed Shelf"), action: #selector(reopenLastClosedShelf), keyEquivalent: "")
            reopen.target = self
            menu.addItem(reopen)
        }

        if shelfManager.shelves.contains(where: { $0.panel?.isVisible ?? false }) {
            let closeAll = NSMenuItem(title: String(localized: "Close All Shelves"), action: #selector(closeAllShelves), keyEquivalent: "")
            closeAll.target = self
            menu.addItem(closeAll)
        }
        addShelfList(to: menu)
        menu.addItem(NSMenuItem.separator())
        // A keyboard command nobody can discover isn't one. These work while
        // a shelf has focus, and this is the only place that says so.
        let shortcuts = NSMenuItem(title: String(localized: "While a shelf is focused: ⌘C copy · ⌘V paste · ⌘⌫ clear · Space preview · Esc close"), action: nil, keyEquivalent: "")
        shortcuts.isEnabled = false
        shortcuts.attributedTitle = NSAttributedString(
            string: shortcuts.title,
            attributes: [.font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize)]
        )
        menu.addItem(shortcuts)
        menu.addItem(NSMenuItem.separator())

        let welcome = NSMenuItem(title: String(localized: "Getting Started…"), action: #selector(showWelcome), keyEquivalent: "")
        welcome.target = self
        menu.addItem(welcome)
        menu.addItem(NSMenuItem(title: String(localized: "Settings…"), action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: String(localized: "Quit UsageTray"), action: #selector(quitApp), keyEquivalent: "q"))
        return menu
    }

    /// Every account's lowest limit, each opening the notch's Usage tab, and
    /// Refresh. The menu bar app's popover, folded into this menu
    /// (`docs/merge-plan.md`, Behaviour).
    private func addUsageSection(to menu: NSMenu) {
        let accounts = usage.accounts
        guard !accounts.isEmpty || usage.failure != nil else { return }
        let header = NSMenuItem(title: String(localized: "Usage"), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if let failure = usage.failure {
            let item = NSMenuItem(title: failure, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        for account in accounts {
            let left = account.leftPercent.map { String(localized: "\(percentText($0)) left") } ?? "—"
            let item = NSMenuItem(
                title: "\(account.provider.displayName) · \(account.title) — \(left)",
                action: #selector(openUsage),
                keyEquivalent: ""
            )
            item.target = self
            item.image = account.provider.logo.map { logo in
                let small = logo.copy() as? NSImage ?? logo
                small.size = NSSize(width: 16, height: 16)
                return small
            }
            menu.addItem(item)
        }
        let refresh = NSMenuItem(
            title: usage.isRefreshing ? String(localized: "Refreshing Usage…") : String(localized: "Refresh Usage"),
            action: usage.isRefreshing ? nil : #selector(refreshUsage),
            keyEquivalent: "r"
        )
        refresh.target = self
        menu.addItem(refresh)
        let report = NSMenuItem(title: String(localized: "Usage Report…"), action: #selector(openUsageReport), keyEquivalent: "")
        report.target = self
        menu.addItem(report)
        menu.addItem(NSMenuItem.separator())
    }

    /// Every open shelf, so none of them can become unreachable.
    ///
    /// A pinned shelf is skipped by `summonShelf()` by design, and a shelf
    /// that isn't the most recent one isn't what the hotkey opens — between
    /// them, a shelf holding real files could end up with no gesture that
    /// brings it back. This is the way back, and it's also what tells the
    /// user their drop went *somewhere* rather than nowhere.
    ///
    /// Split into what's on screen and what was closed, newest first, with
    /// how long ago — a closed shelf that still holds something is only
    /// hidden, and one flat list gave no way to tell the one you just
    /// closed from one put away yesterday.
    private func addShelfList(to menu: NSMenu) {
        let shelves = shelfManager.shelves
        guard shelves.count > 1 || shelves.contains(where: { !$0.store.items.isEmpty }) else { return }

        let onScreen = shelves.filter { $0.panel?.isVisible ?? false }
        let closed = shelves
            .filter { !($0.panel?.isVisible ?? false) }
            .sorted { ($0.closedAt ?? .distantPast) > ($1.closedAt ?? .distantPast) }

        addSection(String(localized: "On Screen"), shelves: onScreen, to: menu)
        addSection(String(localized: "Recently Closed"), shelves: closed, to: menu)
    }

    private func addSection(_ title: String, shelves: [ManagedShelf], to menu: NSMenu) {
        guard !shelves.isEmpty else { return }
        menu.addItem(NSMenuItem.separator())
        let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        for shelf in shelves {
            var summary = shelf.store.items.isEmpty
                ? String(localized: "empty")
                : ShelfItemSummary.title(for: shelf.store.items)
            if let closedAt = shelf.closedAt, !(shelf.panel?.isVisible ?? false) {
                summary += " · " + Self.relativeTime.localizedString(for: closedAt, relativeTo: Date())
            }
            let dot = shelf.colour.isTinted ? "\(shelf.colour.menuSymbol) " : "   "
            let item = NSMenuItem(title: "\(dot)\(shelf.name) — \(summary)", action: #selector(showShelf(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = shelf
            item.state = shelf === shelfManager.activeShelf ? .on : .off
            menu.addItem(item)
        }
    }

    private static let relativeTime: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()
}
