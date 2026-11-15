import Carbon.HIToolbox
import Foundation

/// UserDefaults-backed user preferences. Values here are read once at
/// startup (by GlobalHotkeyManager, CursorShakeDetector, ShelfStagingService)
/// and updated live from SettingsView when the user changes them.
nonisolated enum AppPreferences {
    /// UserDefaults is documented thread-safe; it just isn't annotated
    /// Sendable. Read from the staging service's drop-loading queues too.
    private nonisolated(unsafe) static let defaults = UserDefaults.standard

    private enum Key {
        static let hotkeyKeyCode = "hotkeyKeyCode"
        static let hotkeyModifiers = "hotkeyModifiers"
        static let shakeEnabled = "shakeEnabled"
        static let shakeSensitivity = "shakeSensitivity"
        static let stagingDirectoryPath = "stagingDirectoryPath"
        static let declinedPermissionPrompts = "declinedPermissionPrompts"
        static let dropToMenuBarEnabled = "dropToMenuBarEnabled"
        static let dropToNotchEnabled = "dropToNotchEnabled"
        static let shakeDiagnosticsEnabled = "shakeDiagnosticsEnabled"
        static let modifierTriggerEnabled = "modifierTriggerEnabled"
        static let modifierTriggerKey = "modifierTriggerKey"
        static let dropDestination = "dropDestination"
        static let dragOutOperation = "dragOutOperation"
        static let shelfPosition = "shelfPosition"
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

    /// Whether dropping onto the menu bar icon creates a new shelf.
    static var dropToMenuBarEnabled: Bool {
        get { defaults.object(forKey: Key.dropToMenuBarEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.dropToMenuBarEnabled) }
    }

    /// Whether dropping onto the notch creates a new shelf. Has no effect on
    /// a screen without a notch — `NotchDropTarget` installs nothing there.
    static var dropToNotchEnabled: Bool {
        get { defaults.object(forKey: Key.dropToNotchEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.dropToNotchEnabled) }
    }

    /// Whether holding a modifier while dragging opens a shelf. On by
    /// default, as it is in Dropover: it needs no gesture recognition, so it
    /// keeps working when shake doesn't.
    static var modifierTriggerEnabled: Bool {
        get { defaults.object(forKey: Key.modifierTriggerEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.modifierTriggerEnabled) }
    }

    /// Which modifier. Defaults to ⌃ rather than Dropover's ⇧ because ⇧ is
    /// already taken here: holding it while dragging *out* of a shelf keeps
    /// that shelf open (Tip #10), and one key shouldn't mean two things
    /// during the same drag.
    static var modifierTriggerKey: ModifierDragTrigger.Key {
        get {
            guard let raw = defaults.string(forKey: Key.modifierTriggerKey),
                  let key = ModifierDragTrigger.Key(rawValue: raw)
            else {
                return .control
            }
            return key
        }
        set { defaults.set(newValue.rawValue, forKey: Key.modifierTriggerKey) }
    }

    /// Where a drop on the menu bar icon or the notch lands. Defaults to the
    /// last shelf used — creating one per drop scattered items across shelves
    /// nobody could find again, which is what T5.6 fixed.
    static var dropDestination: DropDestination {
        get {
            guard let raw = defaults.string(forKey: Key.dropDestination),
                  let destination = DropDestination(rawValue: raw)
            else {
                return .lastActive
            }
            return destination
        }
        set { defaults.set(newValue.rawValue, forKey: Key.dropDestination) }
    }

    /// Whether dragging an item out of a shelf copies it or moves it.
    /// Copy by default — a shelf you can empty by accident is worse than one
    /// that keeps a duplicate. Hold ⌘ during a drag to invert it once.
    static var dragOutOperation: DragOutOperation {
        get {
            guard let raw = defaults.string(forKey: Key.dragOutOperation),
                  let operation = DragOutOperation(rawValue: raw)
            else {
                return .copy
            }
            return operation
        }
        set { defaults.set(newValue.rawValue, forKey: Key.dragOutOperation) }
    }

    /// Where a summoned shelf appears. Defaults to following the gesture,
    /// which is what the app did before there was a choice.
    static var shelfPosition: ShelfPosition {
        get {
            guard let raw = defaults.string(forKey: Key.shelfPosition),
                  let position = ShelfPosition(rawValue: raw)
            else {
                return .nearCursor
            }
            return position
        }
        set { defaults.set(newValue.rawValue, forKey: Key.shelfPosition) }
    }

    /// Whether to collect shake-pipeline counters. Off by default — it runs
    /// on every mouse-drag event — and persisted so a diagnosis survives the
    /// relaunch it usually needs.
    static var shakeDiagnosticsEnabled: Bool {
        get { defaults.bool(forKey: Key.shakeDiagnosticsEnabled) }
        set { defaults.set(newValue, forKey: Key.shakeDiagnosticsEnabled) }
    }

    /// Permissions the user dismissed with "Later" in the onboarding alert.
    ///
    /// Persisted so the alert isn't shown again on the next launch either:
    /// the previous version re-ran the whole check from
    /// `applicationDidBecomeActive`, so declining once meant getting the
    /// identical alert every single time the app was activated, forever. The
    /// entry is cleared again as soon as the permission is seen granted, so
    /// revoking it later still earns one fresh prompt.
    static func isPermissionPromptDeclined(_ permission: ShakePermission) -> Bool {
        declinedPermissionPrompts.contains(permission.rawValue)
    }

    static func setPermissionPromptDeclined(_ declined: Bool, for permission: ShakePermission) {
        var stored = declinedPermissionPrompts
        if declined {
            guard stored.insert(permission.rawValue).inserted else { return }
        } else {
            guard stored.remove(permission.rawValue) != nil else { return }
        }
        defaults.set(Array(stored), forKey: Key.declinedPermissionPrompts)
    }

    private static var declinedPermissionPrompts: Set<String> {
        Set(defaults.stringArray(forKey: Key.declinedPermissionPrompts) ?? [])
    }

    /// Custom staging root, if the user picked one — nil means the default
    /// (~/Library/Application Support/UsageTray/Staging). Read once at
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
