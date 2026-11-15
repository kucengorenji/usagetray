import Foundation

/// Moving between a shelf's items while Quick Look is open.
///
/// The preview panel navigates with ← and → on its own when it is the key
/// window — but a shelf lives in a non-activating panel that keeps key focus,
/// so the arrows reached the shelf instead and did nothing. The shelf moves
/// the preview itself; this is the arithmetic, kept apart from AppKit so the
/// edges are testable.
enum QuickLookNavigation {
    /// The item to show after an arrow key, clamped at both ends — the
    /// preview stops at the first and last item rather than wrapping, the
    /// way Finder's does.
    static func index(from current: Int, offset: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(current + offset, 0), count - 1)
    }
}
