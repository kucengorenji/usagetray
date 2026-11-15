import AppKit

/// The closed notch's right-click menu.
enum NotchContextMenu {
    static func show(for event: NSEvent, in view: NSView, target: NotchMenuTarget) {
        let menu = NSMenu()
        let delegate = AppDelegate.shared
        let open = NSMenuItem(title: String(localized: "Open Notch"), action: #selector(NotchMenuTarget.open), keyEquivalent: "")
        open.target = target
        menu.addItem(open)
        let shelf = NSMenuItem(title: String(localized: "Show Shelf"), action: #selector(AppDelegate.toggleShelf), keyEquivalent: "")
        shelf.target = delegate
        menu.addItem(shelf)
        menu.addItem(.separator())
        let settings = NSMenuItem(title: String(localized: "Settings…"), action: #selector(AppDelegate.openSettings), keyEquivalent: ",")
        settings.target = delegate
        menu.addItem(settings)
        let quit = NSMenuItem(title: String(localized: "Quit UsageTray"), action: #selector(AppDelegate.quitApp), keyEquivalent: "q")
        quit.target = delegate
        menu.addItem(quit)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }
}

/// An Objective-C target for the notch's own menu items.
final class NotchMenuTarget: NSObject {
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
    }

    @objc func open() {
        action()
    }
}
