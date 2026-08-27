import Carbon.HIToolbox
import Foundation

/// UserDefaults-backed user preferences. Values here are read once at
/// startup (by GlobalHotkeyManager, CursorShakeDetector, ShelfStagingService)
/// and updated live from SettingsView when the user changes them.
enum AppPreferences {
    private static let defaults = UserDefaults.standard

    private enum Key {
        static let hotkeyKeyCode = "hotkeyKeyCode"
        static let hotkeyModifiers = "hotkeyModifiers"
        static let shakeEnabled = "shakeEnabled"
        static let shakeSensitivity = "shakeSensitivity"
        static let stagingDirectoryPath = "stagingDirectoryPath"
    }

    static var hotkeyKeyCode: UInt32 {
        get {
            guard let stored = defaults.object(forKey: Key.hotkeyKeyCode) as? Int else { return UInt32(kVK_Space) }
            return UInt32(stored)
        }
        set { defaults.set(Int(newValue), forKey: Key.hotkeyKeyCode) }
    }

    static var hotkeyModifiers: UInt32 {
        get {
            guard let stored = defaults.object(forKey: Key.hotkeyModifiers) as? Int else { return UInt32(optionKey) }
            return UInt32(stored)
        }
        set { defaults.set(Int(newValue), forKey: Key.hotkeyModifiers) }
    }

    static var shakeEnabled: Bool {
        get { defaults.object(forKey: Key.shakeEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.shakeEnabled) }
    }

    /// 0 (needs a bigger, faster shake) ... 1 (triggers on a gentler one).
    static var shakeSensitivity: Double {
        get { defaults.object(forKey: Key.shakeSensitivity) as? Double ?? 0.5 }
        set { defaults.set(min(max(newValue, 0), 1), forKey: Key.shakeSensitivity) }
    }

    /// Custom staging root, if the user picked one — nil means the default
    /// (~/Library/Application Support/DropoverClone/Staging). Read once at
    /// launch by ShelfStagingService; changing it takes effect after a
    /// restart rather than migrating already-staged files live.
    static var stagingDirectoryOverride: URL? {
        get {
            guard let path = defaults.string(forKey: Key.stagingDirectoryPath) else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        set { defaults.set(newValue?.path, forKey: Key.stagingDirectoryPath) }
    }
}
