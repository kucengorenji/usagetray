import AppKit
import SwiftUI

struct SettingsView: View {
    @State private var launchAtLoginEnabled = LaunchAtLogin.isEnabled
    @State private var launchAtLoginError: String?

    @State private var shakeEnabled = AppPreferences.shakeEnabled
    @State private var shakeSensitivity = AppPreferences.shakeSensitivity

    @State private var stagingPath = (AppPreferences.stagingDirectoryOverride ?? ShelfStagingService.shared.root).path

    var body: some View {
        Form {
            Section("General") {
                Toggle("Launch at Login", isOn: launchAtLoginBinding)
                if let launchAtLoginError {
                    Text(launchAtLoginError)
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }

            Section("Hotkey") {
                HotkeyRecorderControl()
                Text("Click Record, then press the key combo you want.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section("Shake Gesture") {
                Toggle("Shake to Summon Shelf", isOn: $shakeEnabled)
                    .onChange(of: shakeEnabled) { newValue in
                        AppPreferences.shakeEnabled = newValue
                        CursorShakeDetector.shared.isEnabled = newValue
                    }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Sensitivity")
                    Slider(value: $shakeSensitivity, in: 0 ... 1)
                        .onChange(of: shakeSensitivity) { newValue in
                            AppPreferences.shakeSensitivity = newValue
                            CursorShakeDetector.shared.applySensitivity(newValue)
                        }
                        .disabled(!shakeEnabled)
                }
            }

            Section("Staging Location") {
                Text(stagingPath)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Button("Choose Folder…", action: chooseStagingFolder)
                Text("Applies after restarting Dropover Clone.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(20)
        .frame(width: 380, height: 460)
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLoginEnabled },
            set: { newValue in
                do {
                    try LaunchAtLogin.setEnabled(newValue)
                    launchAtLoginEnabled = newValue
                    launchAtLoginError = nil
                } catch {
                    // Leave the toggle at its previous state and surface why.
                    launchAtLoginError = "Couldn't update Launch at Login: \(error.localizedDescription)"
                }
            }
        )
    }

    private func chooseStagingFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose where Dropover Clone stages shelf items"

        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            AppPreferences.stagingDirectoryOverride = url
            stagingPath = url.appendingPathComponent("DropoverClone Staging").path
        }
    }
}
