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

    static var lastTab: NotchTab {
        get { defaults.string(forKey: Key.lastTab).flatMap(NotchTab.init(rawValue:)) ?? .home }
        set { defaults.set(newValue.rawValue, forKey: Key.lastTab) }
    }
}
