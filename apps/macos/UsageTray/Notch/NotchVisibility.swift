import AppKit

/// When a notch should be on screen at all (`v1-notch.md` D14).
nonisolated enum NotchVisibility {
    /// One on-screen window, as the window server reports it. Bounds and
    /// owner need no Screen Recording permission; only names would.
    struct Window: Equatable, Sendable {
        let bounds: CGRect
        let layer: Int
        let ownerPID: pid_t
        var isApplication = true
    }

    static func isVisible(hidesInFullscreen: Bool, isFullscreen: Bool, isLocked: Bool) -> Bool {
        if isLocked { return false }
        return !(hidesInFullscreen && isFullscreen)
    }

    /// A regular app's normal or floating window covering the whole display,
    /// including its menu bar. Desktop/system panels never count.
    /// `displayBounds` is in the window server's top-left coordinates.
    static func isFullscreen(windows: [Window], displayBounds: CGRect, ownPID: pid_t) -> Bool {
        windows.contains { window in
            window.isApplication && window.layer >= 0 && window.layer < 24
                && window.ownerPID != ownPID
                && window.bounds.insetBy(dx: -1, dy: -1).contains(displayBounds)
        }
    }

    /// A screen's frame in the window server's coordinates: origin at the
    /// top left of the primary display, y growing down.
    static func displayBounds(of screenFrame: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: screenFrame.minX, y: primaryHeight - screenFrame.maxY, width: screenFrame.width, height: screenFrame.height)
    }

    @MainActor
    static func onScreenWindows() -> [Window] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let applications = Set(NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }.map(\.processIdentifier))
        return info.compactMap { entry in
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t
            else {
                return nil
            }
            guard (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { return nil }
            return Window(bounds: bounds, layer: layer, ownerPID: pid, isApplication: applications.contains(pid))
        }
    }
}
