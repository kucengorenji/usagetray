import AppKit
import Carbon.HIToolbox

/// Registers a truly global hotkey via the Carbon Event Manager.
///
/// The previous implementation used `NSEvent.addGlobalMonitorForEvents`,
/// which only *observes* key events — it cannot stop them from reaching the
/// frontmost app, so Opt+Space kept typing a non-breaking space into
/// whatever the user was focused on. `RegisterEventHotKey` actually claims
/// the combo at the OS level (like every other menu-bar hotkey utility),
/// which both consumes the event and, unlike the NSEvent approach, doesn't
/// require Accessibility permission at all.
final class GlobalHotkeyManager {
    static let shared = GlobalHotkeyManager()

    var onHotkeyTriggered: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private let hotKeySignature = GlobalHotkeyManager.fourCharCode("DrOv")

    /// Currently registered combo. Seeded from AppPreferences (Option+Space
    /// if nothing's been customized yet) so a combo picked in Settings
    /// during an earlier run is what actually gets registered at launch,
    /// not just applied for the rest of that session.
    private var keyCode: UInt32 = AppPreferences.hotkeyKeyCode
    private var modifiers: UInt32 = AppPreferences.hotkeyModifiers

    func startMonitoring() {
        stopMonitoring()
        installEventHandler()
        registerHotKey()
    }

    func stopMonitoring() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    /// Rebinds the hotkey to a new key code / modifier combo and restarts
    /// monitoring if it was already active. Modifiers use the Carbon masks
    /// (`optionKey`, `cmdKey`, `shiftKey`, `controlKey`), key codes use the
    /// `kVK_*` constants from Carbon.HIToolbox.
    /// Returns whether the new combo actually registered. Callers should
    /// surface a `false` — see `isRegistered`.
    @discardableResult
    func register(keyCode: UInt32, modifiers: UInt32) -> Bool {
        self.keyCode = keyCode
        self.modifiers = modifiers
        AppPreferences.hotkeyKeyCode = keyCode
        AppPreferences.hotkeyModifiers = modifiers
        // Unconditionally, where this used to be `if hotKeyRef != nil`.
        // RegisterEventHotKey fails when the combo is already claimed by
        // another app, leaving hotKeyRef nil — and that made every later
        // rebind a silent no-op, so the pane showed a combo that had never
        // been registered and the hotkey stayed dead until relaunch.
        startMonitoring()
        return isRegistered
    }

    /// False when the combo is already claimed by another app. Nothing about
    /// that is visible otherwise: the keypress simply goes to whoever owns it.
    var isRegistered: Bool {
        hotKeyRef != nil
    }

    private func installEventHandler() {
        var eventSpec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: OSType(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData -> OSStatus in
                guard let userData, let eventRef else { return OSStatus(eventNotHandledErr) }
                let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                manager.handleHotKeyEvent(eventRef)
                return noErr
            },
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
    }

    private func registerHotKey() {
        let hotKeyID = EventHotKeyID(signature: hotKeySignature, id: 1)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if status == noErr {
            hotKeyRef = ref
        } else {
            hotKeyRef = nil
            // Resolved into a local first: os.Logger interpolation is an
            // autoclosure, and SwiftFormat's `--self remove` strips the
            // `self.` that capturing a property there requires.
            let combo = HotkeyDescription.string(keyCode: keyCode, modifiers: modifiers)
            Log.hotkey.error("Failed to register global hotkey \(combo, privacy: .public) (status \(status)) — most likely already claimed by another app.")
        }
    }

    private func handleHotKeyEvent(_ eventRef: EventRef) {
        var receivedID = EventHotKeyID()
        let error = GetEventParameter(
            eventRef,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &receivedID
        )
        guard error == noErr, receivedID.signature == hotKeySignature else { return }

        DispatchQueue.main.async { [weak self] in
            self?.onHotkeyTriggered?()
        }
    }

    private static func fourCharCode(_ string: String) -> FourCharCode {
        string.unicodeScalars.prefix(4).reduce(FourCharCode(0)) { ($0 << 8) + FourCharCode($1.value) }
    }

    deinit {
        stopMonitoring()
    }
}
