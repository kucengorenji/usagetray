import AppKit
import SwiftUI

/// One Settings pane: what it's called, its toolbar icon, and how tall it
/// needs to be.
private struct SettingsPane {
    let title: String
    let symbol: String
    let height: CGFloat
    let view: AnyView

    static let width: CGFloat = 520

    static var all: [SettingsPane] {
        [
            SettingsPane(title: String(localized: "General"), symbol: "gearshape", height: 470, view: AnyView(GeneralSettings())),
            SettingsPane(title: String(localized: "Notch"), symbol: "rectangle.topthird.inset.filled", height: 740, view: AnyView(NotchSettings())),
            SettingsPane(title: String(localized: "Usage"), symbol: "gauge.with.dots.needle.67percent", height: 640, view: AnyView(UsageSettings())),
            SettingsPane(title: String(localized: "Shelves"), symbol: "square.stack.3d.up", height: 650, view: AnyView(ShelvesSettings())),
            SettingsPane(title: String(localized: "Shake"), symbol: "hand.wave", height: 470, view: AnyView(ShakeSettings())),
            SettingsPane(title: String(localized: "Automation"), symbol: "bolt", height: 500, view: AnyView(AutomationSettings())),
            SettingsPane(title: String(localized: "Excluded Apps"), symbol: "hand.raised.slash", height: 330, view: AnyView(ExcludedAppsSettings()))
        ]
    }
}

/// The Settings window, built the way a Mac app's is: tabs as icons in the
/// toolbar, the title following the pane, and the window growing and
/// shrinking to fit each pane.
///
/// A SwiftUI `TabView` in a plain window drew a segmented control jammed up
/// under the title bar instead, at one height for every pane — so the short
/// ones sat on a slab of empty space.
final class SettingsWindowController: NSWindowController {
    convenience init() {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.transitionOptions = [.crossfade, .allowUserInteraction]
        for pane in SettingsPane.all {
            let hosting = NSHostingController(rootView: pane.view.frame(width: SettingsPane.width, height: pane.height))
            hosting.sizingOptions = [.preferredContentSize]
            hosting.title = pane.title
            let item = NSTabViewItem(viewController: hosting)
            item.label = pane.title
            item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
            tabs.addTabViewItem(item)
        }

        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false // reused on next open, not recreated
        self.init(window: window)
        window.center()
    }
}

/// The same panes for SwiftUI's `Settings` scene, which `App` requires. The
/// app opens `SettingsWindowController` itself; this is the fallback.
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            NotchSettings().tabItem { Label("Notch", systemImage: "rectangle.topthird.inset.filled") }
            UsageSettings().tabItem { Label("Usage", systemImage: "gauge.with.dots.needle.67percent") }
            ShelvesSettings().tabItem { Label("Shelves", systemImage: "square.stack.3d.up") }
            ShakeSettings().tabItem { Label("Shake", systemImage: "hand.wave") }
            AutomationSettings().tabItem { Label("Automation", systemImage: "bolt") }
            ExcludedAppsSettings().tabItem { Label("Excluded Apps", systemImage: "hand.raised.slash") }
        }
        .frame(width: SettingsPane.width, height: 560)
    }
}
