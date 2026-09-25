import AppKit

/// Apps in which the automatic triggers — shake and hold-a-key — stay out
/// of the way.
///
/// Some apps are all drag-and-wiggle: a design tool, a game, a DAW. A shelf
/// jumping up every time the cursor moves fast mid-drag there is noise, and
/// turning shake off everywhere to stop it throws away the gesture in every
/// other app. The hotkey, the menu bar and the notch still work anywhere:
/// they're asked for on purpose.
enum AppExclusions {
    static let key = "excludedBundleIDs"

    static var bundleIDs: [String] {
        get { UserDefaults.standard.stringArray(forKey: key) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static func isExcluded(_ bundleID: String?, in list: [String] = bundleIDs) -> Bool {
        guard let bundleID else { return false }
        return list.contains(bundleID)
    }

    /// The app a drag is happening in is the frontmost one — the drag
    /// started there, and dragging doesn't change which app is active.
    static var frontmostIsExcluded: Bool {
        isExcluded(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }
}
