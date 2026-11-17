import AppKit

/// One display, as plain values, so every rule about where a notch goes can
/// be tested without that display attached.
nonisolated struct NotchScreen: Equatable, Sendable {
    let displayID: CGDirectDisplayID
    let frame: NSRect
    let visibleFrame: NSRect
    let safeAreaTop: CGFloat
    let leftArea: NSRect?
    let rightArea: NSRect?
    var isBuiltIn = false
}

/// Where one notch lives: which display, and the closed notch's rect in
/// screen coordinates — the hardware cut-out, or the simulated notch drawn
/// on a display without one.
nonisolated struct NotchPlacement: Equatable, Sendable {
    let displayID: CGDirectDisplayID
    let screenFrame: NSRect
    let notchRect: NSRect
    let isHardware: Bool
}

/// Which displays get a notch (`v1-notch.md` D3).
nonisolated enum NotchDisplayMode: String, CaseIterable, Sendable {
    /// Every display with a hardware notch, and the main display (the one
    /// with the menu bar) whether it has one or not — so the notch is on
    /// the external display the user works on, lid open or closed. Stored
    /// under its old name: it used to mean notched displays only.
    case automatic = "notchedDisplays"
    /// Only the display with the menu bar.
    case mainDisplay
    /// Every display: hardware notches where there are some, a virtual one
    /// everywhere else.
    case allDisplays
    case builtInDisplay
    case externalDisplay
}

/// Where the notch is, as pure geometry so the rules are testable without a
/// notched display attached.
nonisolated enum NotchGeometry {
    /// How wide the closed notch's right wing can be: up to `maximum`, but
    /// stopping, flare and all, `gap` short of the nearest menu bar icon
    /// right of the notch. Nil when that leaves less than `minimum`, too
    /// little for what a wing holds. `iconMinXs` are the left edges of the
    /// icons on the notch's display, in screen points.
    static func activityWing(
        notchMaxX: CGFloat,
        iconMinXs: [CGFloat],
        flare: CGFloat,
        gap: CGFloat = 4,
        minimum: CGFloat,
        maximum: CGFloat
    ) -> CGFloat? {
        // An icon starting under the notch is one it hides anyway.
        guard let nearest = iconMinXs.filter({ $0 >= notchMaxX }).min() else { return maximum }
        let room = (nearest - notchMaxX - flare - gap).rounded(.down)
        return room >= minimum ? min(maximum, room) : nil
    }

    /// Used when macOS reports a top safe-area inset (i.e. there *is* a
    /// notch) but not the auxiliary areas either side of it. Roughly the
    /// physical notch width on the 14"/16" MacBook Pro.
    static let fallbackNotchWidth: CGFloat = 200

    /// The built-in notch's width for its height when no notched display is
    /// attached to measure: 185 × 32 pt on a 14" MacBook Pro.
    static let defaultNotchAspect: CGFloat = 185.0 / 32.0

    /// The hardware notch's bottom corner radius, as a share of its height:
    /// 9 pt on a 32 pt notch.
    static let bottomRadiusRatio: CGFloat = 9.0 / 32.0

    /// The virtual notch's height when the menu bar's height can't be read —
    /// it auto-hides, so the visible frame reaches the top of the screen.
    static let fallbackMenuBarHeight: CGFloat = 24

    /// The notch's rect in screen coordinates, or nil on a screen without
    /// one. Derived from the gap between the two menu bar areas macOS
    /// reports either side of the camera housing.
    static func notchRect(screenFrame: NSRect, safeAreaTop: CGFloat, leftArea: NSRect?, rightArea: NSRect?) -> NSRect? {
        guard safeAreaTop > 0 else { return nil }

        let bottom = screenFrame.maxY - safeAreaTop

        if let leftArea, let rightArea, rightArea.minX > leftArea.maxX {
            return NSRect(x: leftArea.maxX, y: bottom, width: rightArea.minX - leftArea.maxX, height: safeAreaTop)
        }

        return NSRect(
            x: screenFrame.midX - (fallbackNotchWidth / 2),
            y: bottom,
            width: fallbackNotchWidth,
            height: safeAreaTop
        )
    }

    /// The notch drawn on a display without one, shaped like the hardware:
    /// centred, flush with the top edge, as tall as that display's menu bar
    /// and as wide as the built-in notch is for its height (`aspect`,
    /// width ÷ height).
    static func virtualNotchRect(screenFrame: NSRect, visibleFrame: NSRect, aspect: CGFloat = defaultNotchAspect) -> NSRect {
        let menuBar = screenFrame.maxY - visibleFrame.maxY
        let height = menuBar > 0 ? menuBar : fallbackMenuBarHeight
        // Even, so it is centred on whole points.
        let width = (height * aspect / 2).rounded() * 2
        return NSRect(
            x: screenFrame.midX - width / 2,
            y: screenFrame.maxY - height,
            width: width,
            height: height
        )
    }

    /// The bottom corner radius of a notch this tall, hardware or simulated.
    static func bottomRadius(forHeight height: CGFloat) -> CGFloat {
        (height * bottomRadiusRatio).rounded()
    }

    /// Width ÷ height of the first hardware notch among `screens`, so a
    /// simulated notch matches the built-in one next to it; nil without one.
    static func hardwareAspect(of screens: [NotchScreen]) -> CGFloat? {
        for screen in screens {
            if let rect = notchRect(
                screenFrame: screen.frame,
                safeAreaTop: screen.safeAreaTop,
                leftArea: screen.leftArea,
                rightArea: screen.rightArea
            ), rect.height > 0 {
                return rect.width / rect.height
            }
        }
        return nil
    }

    static func placement(for screen: NotchScreen, aspect: CGFloat = defaultNotchAspect) -> NotchPlacement {
        if let hardware = notchRect(
            screenFrame: screen.frame,
            safeAreaTop: screen.safeAreaTop,
            leftArea: screen.leftArea,
            rightArea: screen.rightArea
        ) {
            return NotchPlacement(displayID: screen.displayID, screenFrame: screen.frame, notchRect: hardware, isHardware: true)
        }
        return NotchPlacement(
            displayID: screen.displayID,
            screenFrame: screen.frame,
            notchRect: virtualNotchRect(screenFrame: screen.frame, visibleFrame: screen.visibleFrame, aspect: aspect),
            isHardware: false
        )
    }

    /// The notches to show, one per chosen display. `screens` is in
    /// `NSScreen.screens` order: the first is the one with the menu bar.
    static func placements(for screens: [NotchScreen], mode: NotchDisplayMode) -> [NotchPlacement] {
        let aspect = hardwareAspect(of: screens) ?? defaultNotchAspect
        let all = screens.map { placement(for: $0, aspect: aspect) }
        switch mode {
        case .allDisplays:
            return all
        case .mainDisplay:
            return Array(all.prefix(1))
        case .builtInDisplay:
            return screens.enumerated().filter(\.element.isBuiltIn).map { all[$0.offset] }
        case .externalDisplay:
            return screens.indices.first { !screens[$0].isBuiltIn }.map { [all[$0]] } ?? []
        case .automatic:
            // Every hardware notch, and the main display whatever it is:
            // docked to an external display, that is where the work is.
            return all.enumerated().filter { index, placement in index == 0 || placement.isHardware }.map(\.element)
        }
    }

    @MainActor
    static func screen(_ screen: NSScreen) -> NotchScreen {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return NotchScreen(
            displayID: number?.uint32Value ?? 0,
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            safeAreaTop: screen.safeAreaInsets.top,
            leftArea: screen.auxiliaryTopLeftArea,
            rightArea: screen.auxiliaryTopRightArea,
            isBuiltIn: number.map { CGDisplayIsBuiltin($0.uint32Value) != 0 } ?? false
        )
    }

    @MainActor
    static func notchRect(for screen: NSScreen) -> NSRect? {
        notchRect(
            screenFrame: screen.frame,
            safeAreaTop: screen.safeAreaInsets.top,
            leftArea: screen.auxiliaryTopLeftArea,
            rightArea: screen.auxiliaryTopRightArea
        )
    }

    /// The first screen that has a notch, if any.
    @MainActor
    static var notchedScreen: NSScreen? {
        NSScreen.screens.first { notchRect(for: $0) != nil }
    }
}
