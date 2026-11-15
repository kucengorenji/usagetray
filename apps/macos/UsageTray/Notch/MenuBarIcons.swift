import AppKit
import ApplicationServices

/// Where the menu bar's icons (status items) are, so the closed notch's
/// wings can stop short of the first one beside the notch.
///
/// There is no window per icon to measure — the menu bar draws them all in
/// one — so each app's `AXExtrasMenuBar` is asked, which needs the
/// Accessibility permission the shake gesture already has. Without it this
/// finds nothing and the wings keep their full width.
nonisolated enum MenuBarIcons {
    /// How long one app may take to answer: a hung app mustn't hold up the
    /// rest.
    private static let timeout: Float = 0.1

    /// Each icon's horizontal extent as its distance from the right edge of
    /// the screen it was measured on. The icons are laid out from the right
    /// edge in, the same on every display's menu bar, so this places them
    /// on any display (`NotchWindowController.fitActivityWings`). Slow — every running app
    /// is asked, all at once — so call it off the main actor. `screens`
    /// are the displays' frames.
    static func distancesFromRightEdge(screens: [NSRect]) -> [CGFloat] {
        guard AXIsProcessTrusted() else { return [] }
        let apps = NSWorkspace.shared.runningApplications
        let lock = NSLock()
        var distances: [CGFloat] = []
        DispatchQueue.concurrentPerform(iterations: apps.count) { index in
            let found = iconMinXs(of: apps[index].processIdentifier).compactMap { minX -> CGFloat? in
                // Accessibility's x is the screens' own; find whose bar it is on.
                guard let screen = screens.first(where: { minX >= $0.minX && minX < $0.maxX }) else { return nil }
                return screen.maxX - minX
            }
            lock.lock()
            distances += found
            lock.unlock()
        }
        return distances
    }

    private static func iconMinXs(of pid: pid_t) -> [CGFloat] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, "AXExtrasMenuBar" as CFString, &bar) == .success,
              let bar, CFGetTypeID(bar) == AXUIElementGetTypeID()
        else { return [] }
        var children: CFTypeRef?
        AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &children) // swiftlint:disable:this force_cast
        return ((children as? [AXUIElement]) ?? []).compactMap { icon in
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(icon, kAXPositionAttribute as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXValueGetTypeID()
            else { return nil }
            var point = CGPoint.zero
            AXValueGetValue(value as! AXValue, .cgPoint, &point) // swiftlint:disable:this force_cast
            return point.x
        }
    }
}
