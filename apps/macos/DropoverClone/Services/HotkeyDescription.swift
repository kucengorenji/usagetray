import Carbon.HIToolbox
import Foundation

/// Turns a Carbon key code + modifier mask into something a person can read.
///
/// Shared by the Settings recorder and the status menu, which used to
/// disagree: the menu had "Opt + Space" hardcoded, so it kept claiming that
/// combo after the hotkey had been rebound to something else.
enum HotkeyDescription {
    /// The combo currently registered.
    static var current: String {
        string(keyCode: AppPreferences.hotkeyKeyCode, modifiers: AppPreferences.hotkeyModifiers)
    }

    static func string(keyCode: UInt32, modifiers: UInt32) -> String {
        modifierSymbols(modifiers) + keyName(for: keyCode)
    }

    static func modifierSymbols(_ modifiers: UInt32) -> String {
        // Apple's canonical order for a shortcut: ⌃⌥⇧⌘.
        var symbols = ""
        if modifiers & UInt32(controlKey) != 0 { symbols += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { symbols += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { symbols += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { symbols += "⌘" }
        return symbols
    }

    /// Keys with no printable character, or whose character would be
    /// unreadable on its own. Everything else is resolved from the user's
    /// actual keyboard layout below.
    private static let namedKeys: [Int: String] = [
        kVK_Space: "Space",
        kVK_Return: "Return",
        kVK_ANSI_KeypadEnter: "Enter",
        kVK_Tab: "Tab",
        kVK_Escape: "Esc",
        kVK_Delete: "Delete",
        kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←",
        kVK_RightArrow: "→",
        kVK_UpArrow: "↑",
        kVK_DownArrow: "↓",
        kVK_Home: "Home",
        kVK_End: "End",
        kVK_PageUp: "Page Up",
        kVK_PageDown: "Page Down",
        kVK_Help: "Help",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4",
        kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"
    ]

    /// The label for one key. Previously a five-entry switch that fell
    /// through to `"Key 2"`, so rebinding to ⌥D read "⌥Key 2" — the pane
    /// couldn't tell the user what they had just pressed.
    static func keyName(for keyCode: UInt32) -> String {
        if let named = namedKeys[Int(keyCode)] {
            return named
        }
        if let character = printableCharacter(for: keyCode), !character.isEmpty {
            return character.uppercased()
        }
        return "Key \(keyCode)"
    }

    /// Asks the current keyboard layout what this key types, so a French or
    /// Dvorak layout gets its own letters rather than a US-QWERTY guess.
    private static func printableCharacter(for keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let rawLayoutData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else {
            return nil
        }

        let layoutData = Unmanaged<CFData>.fromOpaque(rawLayoutData).takeUnretainedValue() as Data
        return layoutData.withUnsafeBytes { buffer -> String? in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }

            var deadKeyState: UInt32 = 0
            var characters = [UniChar](repeating: 0, count: 4)
            var length = 0

            // kUCKeyActionDisplay: what the key is labelled with, which is
            // what belongs in a shortcut, not what it would type right now
            // under the modifiers being held.
            let status = UCKeyTranslate(
                layout,
                UInt16(keyCode),
                UInt16(kUCKeyActionDisplay),
                0,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit),
                &deadKeyState,
                characters.count,
                &length,
                &characters
            )

            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: characters, count: length)
        }
    }

    /// Whether a captured combo is safe to register globally.
    ///
    /// `RegisterEventHotKey` claims a combo system-wide, so a bare key — or
    /// one held only with Shift — would swallow that key in *every* app for
    /// as long as Dropover Clone runs. Requiring one of ⌘/⌥/⌃ is what every
    /// shortcut recorder does, and for the same reason.
    static func isRegisterable(modifiers: UInt32) -> Bool {
        let required = UInt32(cmdKey) | UInt32(optionKey) | UInt32(controlKey)
        return modifiers & required != 0
    }
}
