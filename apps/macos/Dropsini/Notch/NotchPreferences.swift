import Foundation

/// Settings → Notch, backed by UserDefaults.
nonisolated enum NotchPreferences {
    /// UserDefaults is documented thread-safe; it just isn't annotated
    /// Sendable.
    private nonisolated(unsafe) static let defaults = UserDefaults.standard

    private enum Key {
        static let isEnabled = "notch.enabled"
        static let displayMode = "notch.displayMode"
        static let opensOnHover = "notch.opensOnHover"
        static let gesturesEnabled = "notch.gestures"
        static let hapticsEnabled = "notch.haptics"
        static let lastTab = "notch.lastTab"
        static let hidesInFullscreen = "notch.hidesInFullscreen"
        static let mediaEnabled = "notch.media"
        static let prefersYouTubeMusic = "notch.prefersYouTubeMusic"
        static let showsMenuBarIcon = "showsMenuBarIcon"
        static let appearance = "notch.appearance"
    }

    /// The notch is the app's home, so it is on unless switched off.
    static var isEnabled: Bool {
        get { defaults.object(forKey: Key.isEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.isEnabled) }
    }

    static var displayMode: NotchDisplayMode {
        get { defaults.string(forKey: Key.displayMode).flatMap(NotchDisplayMode.init(rawValue:)) ?? .notchedDisplays }
        set { defaults.set(newValue.rawValue, forKey: Key.displayMode) }
    }

    static var behaviour: NotchBehaviour {
        get {
            NotchBehaviour(
                opensOnHover: defaults.object(forKey: Key.opensOnHover) as? Bool ?? false,
                gesturesEnabled: defaults.object(forKey: Key.gesturesEnabled) as? Bool ?? true,
                hapticsEnabled: defaults.object(forKey: Key.hapticsEnabled) as? Bool ?? true
            )
        }
        set {
            defaults.set(newValue.opensOnHover, forKey: Key.opensOnHover)
            defaults.set(newValue.gesturesEnabled, forKey: Key.gesturesEnabled)
            defaults.set(newValue.hapticsEnabled, forKey: Key.hapticsEnabled)
        }
    }

    /// A fullscreen video or game hides that display's notch.
    static var hidesInFullscreen: Bool {
        get { defaults.object(forKey: Key.hidesInFullscreen) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.hidesInFullscreen) }
    }

    /// Now Playing in the notch. Off stops the helper process altogether.
    static var mediaEnabled: Bool {
        get { defaults.object(forKey: Key.mediaEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.mediaEnabled) }
    }

    /// While YouTube Music is open in a browser, the notch shows and
    /// controls it rather than whatever else the system reports.
    static var prefersYouTubeMusic: Bool {
        get { defaults.object(forKey: Key.prefersYouTubeMusic) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.prefersYouTubeMusic) }
    }

    /// The menu bar icon (D17). Only ever hidden while the notch is on —
    /// otherwise nothing would be left to reach Settings from.
    static var showsMenuBarIcon: Bool {
        get { !isEnabled || (defaults.object(forKey: Key.showsMenuBarIcon) as? Bool ?? true) }
        set { defaults.set(newValue, forKey: Key.showsMenuBarIcon) }
    }

    /// How the open notch is drawn (`docs/merge-plan.md`, UI direction).
    static var appearance: NotchAppearance {
        get { defaults.string(forKey: Key.appearance).flatMap(NotchAppearance.init(rawValue:)) ?? .liquidGlass }
        set { defaults.set(newValue.rawValue, forKey: Key.appearance) }
    }

    static var lastTab: NotchTab {
        get { defaults.string(forKey: Key.lastTab).flatMap(NotchTab.init(rawValue:)) ?? .home }
        set { defaults.set(newValue.rawValue, forKey: Key.lastTab) }
    }
}

/// The open notch's material. The closed notch is black in both, so it
/// keeps blending into the hardware.
nonisolated enum NotchAppearance: String, CaseIterable, Sendable {
    /// Dark glass over whatever is behind it.
    case liquidGlass
    /// The pure black body of Dropsini 6.0.
    case classic
}
