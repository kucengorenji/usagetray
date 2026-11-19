import AppKit

/// The two ways another app can reach a shelf without the pointer: the
/// Services menu, and a URL.
///
/// Both are local — no network, no extension target, no entitlement. They
/// were written off early alongside the cloud features; reading Dropover's
/// bundle showed they are a much cheaper class than that.
enum ExternalRequest {
    /// `usagetray://` URLs the app answers.
    enum Action: String {
        /// Open a shelf with whatever is on the clipboard.
        case clipboard
        /// Open (or bring back) a shelf.
        case shelf
        /// Bring back the last shelf that was closed.
        case reopen

        /// The app's own scheme, and the ones it answered under its earlier
        /// names (Dropsini, DropoverClone) — so a Shortcut or script written
        /// back then keeps working.
        static let schemes: Set<String> = ["usagetray", "dropsini", "dropoverclone"]

        /// Parses a URL of the form `usagetray://clipboard`.
        static func from(_ url: URL) -> Action? {
            guard let scheme = url.scheme?.lowercased(), schemes.contains(scheme) else { return nil }
            // Accept both usagetray://shelf and usagetray:///shelf,
            // since people and scripts write both.
            let name = url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return Action(rawValue: name.lowercased())
        }
    }

    /// `usagetray://notch` opens the notch on the tab it was last on;
    /// `usagetray://notch/usage` (or `home`, `music`, `tray`, `settings`) on that tab.
    struct NotchRoute: Equatable {
        let tab: NotchTab?

        static func from(_ url: URL) -> NotchRoute? {
            guard let scheme = url.scheme?.lowercased(), Action.schemes.contains(scheme) else { return nil }
            var parts = url.pathComponents.filter { $0 != "/" }
            if let host = url.host, !host.isEmpty {
                parts.insert(host, at: 0)
            }
            guard parts.first?.lowercased() == "notch", parts.count <= 2 else { return nil }
            guard let name = parts.dropFirst().first else { return NotchRoute(tab: nil) }
            guard let tab = NotchTab(rawValue: name.lowercased()) else { return nil }
            return NotchRoute(tab: tab)
        }
    }
}
