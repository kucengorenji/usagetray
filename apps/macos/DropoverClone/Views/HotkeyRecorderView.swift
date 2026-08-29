import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Bridges a tiny AppKit view into SwiftUI purely to capture a raw keyDown
/// while "recording" — SwiftUI has no API for reading an arbitrary key
/// combo directly, so this is the standard, minimal way to do it.
struct HotkeyRecorderView: NSViewRepresentable {
    @Binding var isRecording: Bool
    var onCapture: (UInt32, UInt32) -> Void
    /// Esc, which cancels rather than being recorded as the combo.
    var onCancel: () -> Void

    func makeNSView(context: Context) -> RecorderNSView {
        let view = RecorderNSView()
        view.onCapture = { keyCode, modifiers in
            onCapture(keyCode, modifiers)
        }
        view.onCancel = onCancel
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
        var onCancel: (() -> Void)?

        override var acceptsFirstResponder: Bool {
            true
        }

        override func keyDown(with event: NSEvent) {
            guard isRecording else {
                super.keyDown(with: event)
                return
            }

            // Esc backs out instead of becoming the shortcut — recording used
            // to be a state with no way out except pressing something you
            // then had to undo.
            guard Int(event.keyCode) != kVK_Escape else {
                onCancel?()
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
    /// Why the last capture didn't take. Both cases are otherwise invisible:
    /// the combo looks accepted while nothing has actually been registered.
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(HotkeyDescription.string(keyCode: keyCode, modifiers: modifiers))
                    .frame(minWidth: 90)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.06))
                    .cornerRadius(6)

                Button(isRecording ? "Press keys… (Esc to cancel)" : "Record") {
                    isRecording.toggle()
                    message = nil
                }
            }

            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundColor(.orange)
            }
        }
        .background(
            HotkeyRecorderView(
                isRecording: $isRecording,
                onCapture: capture,
                onCancel: { isRecording = false }
            )
            .frame(width: 0, height: 0)
        )
    }

    private func capture(_ newKeyCode: UInt32, _ newModifiers: UInt32) {
        // A bare key would be claimed system-wide, swallowing it in every
        // app for as long as this one runs.
        guard HotkeyDescription.isRegisterable(modifiers: newModifiers) else {
            message = "Add ⌘, ⌥ or ⌃ — a shortcut without one would swallow that key in every app."
            return
        }

        isRecording = false
        keyCode = newKeyCode
        modifiers = newModifiers

        guard GlobalHotkeyManager.shared.register(keyCode: newKeyCode, modifiers: newModifiers) else {
            message = "\(HotkeyDescription.string(keyCode: newKeyCode, modifiers: newModifiers)) is already claimed by another app — pick a different combo."
            return
        }
        message = nil
    }
}
