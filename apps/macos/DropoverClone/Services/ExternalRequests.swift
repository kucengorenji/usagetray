import AppKit

/// The two ways another app can reach a shelf without the pointer: the
/// Services menu, and a URL.
///
/// Both are local — no network, no extension target, no entitlement. They
/// were written off early alongside the cloud features; reading Dropover's
/// bundle showed they are a much cheaper class than that.
enum ExternalRequest {
    /// `dropoverclone://` URLs the app answers.
    enum Action: String {
        /// Open a shelf with whatever is on the clipboard.
        case clipboard
        /// Open (or bring back) a shelf.
        case shelf
        /// Bring back the last shelf that was closed.
        case reopen

        /// Parses a URL of the form `dropoverclone://clipboard`.
        static func from(_ url: URL) -> Action? {
            guard url.scheme == "dropoverclone" else { return nil }
            // Accept both dropoverclone://shelf and dropoverclone:///shelf,
            // since people and scripts write both.
            let name = url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return Action(rawValue: name.lowercased())
        }
    }
}
