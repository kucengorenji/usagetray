import SwiftUI
import AppKit
import Carbon.HIToolbox

/// Bridges a tiny AppKit view into SwiftUI purely to capture a raw keyDown
/// while "recording" — SwiftUI has no API for reading an arbitrary key
/// combo directly, so this is the standard, minimal way to do it.
struct HotkeyRecorderView: NSViewRepresentable {
    @Binding var isRecording: Bool
    var onCapture: (UInt32, UInt32) -> Void

    func makeNSView(context: Context) -> RecorderNSView {
        let view = RecorderNSView()
        view.onCapture = { keyCode, modifiers in
            onCapture(keyCode, modifiers)
        }
        return view
    }

    func updateNSView(_ nsView: RecorderNSView, context: Context) {
        nsView.isRecording = isRecording
        if isRecording {
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
            }
        }
    }

    final class RecorderNSView: NSView {
        var isRecording = false
        var onCapture: ((UInt32, UInt32) -> Void)?

        override var acceptsFirstResponder: Bool { true }

        override func keyDown(with event: NSEvent) {
            guard isRecording else {
                super.keyDown(with: event)
                return
            }

            var carbonModifiers: UInt32 = 0
            if event.modifierFlags.contains(.command) { carbonModifiers |= UInt32(cmdKey) }
            if event.modifierFlags.contains(.option) { carbonModifiers |= UInt32(optionKey) }
            if event.modifierFlags.contains(.control) { carbonModifiers |= UInt32(controlKey) }
            if event.modifierFlags.contains(.shift) { carbonModifiers |= UInt32(shiftKey) }

            onCapture?(UInt32(event.keyCode), carbonModifiers)
        }
    }
}

/// The visible control: current combo + a Record button, backed by
/// HotkeyRecorderView above.
struct HotkeyRecorderControl: View {
    @State private var keyCode: UInt32 = AppPreferences.hotkeyKeyCode
    @State private var modifiers: UInt32 = AppPreferences.hotkeyModifiers
    @State private var isRecording = false

    var body: some View {
        HStack(spacing: 8) {
            Text(displayString)
                .frame(minWidth: 90)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.06))
                .cornerRadius(6)

            Button(isRecording ? "Press keys…" : "Record") {
                isRecording.toggle()
            }
        }
        .background(
            HotkeyRecorderView(isRecording: $isRecording) { newKeyCode, newModifiers in
                keyCode = newKeyCode
                modifiers = newModifiers
                isRecording = false
                GlobalHotkeyManager.shared.register(keyCode: newKeyCode, modifiers: newModifiers)
            }
            .frame(width: 0, height: 0)
        )
    }

    private var displayString: String {
        var parts: [String] = []
        if modifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
        if modifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
        if modifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
        if modifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }
        parts.append(Self.keyName(for: keyCode))
        return parts.joined()
    }

    private static func keyName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "Return"
        case kVK_Tab: return "Tab"
        case kVK_Escape: return "Esc"
        case kVK_Delete: return "Delete"
        default: return "Key \(keyCode)"
        }
    }
}
