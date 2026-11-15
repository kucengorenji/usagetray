import AppKit
import Combine
import SwiftUI

// The Settings panes. Each is its own view so the window can size itself to
// the pane on screen, the way a Mac settings window does, rather than every
// pane sharing the height of the tallest.
//
// Explanations sit in section footers, not in rows: a caption inside a
// grouped section is drawn as a row of its own, with separators, and read
// as one more setting.

struct GeneralSettings: View {
    @State private var launchAtLoginEnabled = LaunchAtLogin.isEnabled
    @State private var launchAtLoginError: String?
    @AppStorage(VisualEffectBackground.preferenceKey) private var prefersLiquidGlass = true
    @State private var stagingURL = ShelfStagingService.resolvedRoot(override: AppPreferences.stagingDirectoryOverride)

    var body: some View {
        Form {
            Section {
                Toggle("Launch at Login", isOn: launchAtLoginBinding)
                if let launchAtLoginError {
                    Text(launchAtLoginError)
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }

            // Only offered where it exists; earlier systems have the classic
            // look and nothing to choose between.
            if VisualEffectBackground.liquidGlassAvailable {
                Section {
                    Toggle("Liquid Glass Shelves", isOn: $prefersLiquidGlass)
                } header: {
                    Text("Appearance")
                } footer: {
                    Text("Shelves in the system's Liquid Glass. Turn it off for the darker, denser classic look.").settingsFooter()
                }
            }

            Section {
                LabeledContent("Show or Hide a Shelf") {
                    HotkeyRecorderControl()
                }
            } header: {
                Text("Keyboard Shortcut")
            } footer: {
                Text("Click Record, then press the key combo you want.").settingsFooter()
            }

            Section {
                LabeledContent("Shelf Items") {
                    HStack(spacing: 8) {
                        Text(stagingURL.path)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(stagingURL.path)
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([stagingURL])
                        }
                        Button("Change…", action: chooseStagingFolder)
                    }
                }
            } header: {
                Text("Storage")
            } footer: {
                Text("Where copies of everything on your shelves are kept. A new location applies after restarting UsageTray.").settingsFooter()
            }
        }
        .formStyle(.grouped)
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
                    launchAtLoginError = String(localized: "Couldn't update Launch at Login: \(error.localizedDescription)")
                }
            }
        )
    }

    private func chooseStagingFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose where UsageTray keeps shelf items")

        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            AppPreferences.stagingDirectoryOverride = url
            stagingURL = ShelfStagingService.resolvedRoot(override: url)
        }
    }
}

struct ShelvesSettings: View {
    @State private var modifierTriggerEnabled = AppPreferences.modifierTriggerEnabled
    @State private var modifierTriggerKey = AppPreferences.modifierTriggerKey
    @State private var shelfPosition = AppPreferences.shelfPosition
    @State private var dropDestination = AppPreferences.dropDestination
    @State private var dragOutOperation = AppPreferences.dragOutOperation
    @State private var dropToMenuBarEnabled = AppPreferences.dropToMenuBarEnabled
    @State private var dropToNotchEnabled = AppPreferences.dropToNotchEnabled

    var body: some View {
        Form {
            Section {
                Toggle("Hold a Key While Dragging", isOn: $modifierTriggerEnabled)
                    .onChange(of: modifierTriggerEnabled) { newValue in
                        AppPreferences.modifierTriggerEnabled = newValue
                    }
                Picker("Key", selection: $modifierTriggerKey) {
                    ForEach(ModifierDragTrigger.Key.allCases) { key in
                        Text(key.displayName).tag(key)
                    }
                }
                .disabled(!modifierTriggerEnabled)
                .onChange(of: modifierTriggerKey) { newValue in
                    AppPreferences.modifierTriggerKey = newValue
                    CursorShakeDetector.shared.applyModifierKey(newValue)
                }
            } header: {
                Text("Opening a Shelf")
            } footer: {
                Text("Hold the key for a moment mid-drag and a shelf opens. It recognises no gesture, so it keeps working when shake doesn't. Shake itself is in the Shake tab.").settingsFooter()
            }

            Section {
                Toggle("Menu Bar Icon", isOn: $dropToMenuBarEnabled)
                    .onChange(of: dropToMenuBarEnabled) { newValue in
                        AppPreferences.dropToMenuBarEnabled = newValue
                    }
                // Hidden rather than disabled on a Mac without a notch:
                // there's nothing to explain, the target simply can't exist.
                if NotchGeometry.notchedScreen != nil, !NotchPreferences.isEnabled {
                    Toggle("Notch", isOn: $dropToNotchEnabled)
                        .onChange(of: dropToNotchEnabled) { newValue in
                            AppPreferences.dropToNotchEnabled = newValue
                            NotchDropTarget.shared.refresh()
                        }
                }
            } header: {
                Text("Drop Targets")
            } footer: {
                Text("Drop files on these to put them on a shelf without opening one first.").settingsFooter()
            }

            Section {
                Picker("Shelves Appear", selection: $shelfPosition) {
                    ForEach(ShelfPosition.allCases) { position in
                        Text(position.displayName).tag(position)
                    }
                }
                .onChange(of: shelfPosition) { newValue in
                    AppPreferences.shelfPosition = newValue
                }
                Picker("Dropped Files Go To", selection: $dropDestination) {
                    ForEach(DropDestination.allCases) { destination in
                        Text(destination.displayName).tag(destination)
                    }
                }
                .onChange(of: dropDestination) { newValue in
                    AppPreferences.dropDestination = newValue
                }
            } header: {
                Text("Placement")
            } footer: {
                Text(verbatim: dropDestination.explanation).settingsFooter()
            }

            Section {
                Picker("Dragging an Item Out", selection: $dragOutOperation) {
                    ForEach(DragOutOperation.allCases) { operation in
                        Text(operation.shortName).tag(operation)
                    }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .onChange(of: dragOutOperation) { newValue in
                    AppPreferences.dragOutOperation = newValue
                }
            } header: {
                Text("Dragging Out")
            } footer: {
                Text("\(dragOutOperation.consequence) Hold ⌘ as you start a drag to do the opposite just that once, and ⇧ to keep the shelf open afterwards.").settingsFooter()
            }
        }
        .formStyle(.grouped)
    }
}

struct ShakeSettings: View {
    @State private var shakeEnabled = AppPreferences.shakeEnabled
    @State private var shakeSensitivity = AppPreferences.shakeSensitivity
    @State private var permissionStates: [ShakePermission: Bool] = Self.currentPermissionStates()

    /// The onboarding alert is shown at most once and never nags again, so
    /// this pane is the standing way back to a permission that was dismissed
    /// or later revoked. Polled rather than observed: TCC has no change
    /// notification, and the window is only on screen while the user is
    /// looking at it.
    private let permissionPoll = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section {
                Toggle("Shake to Open a Shelf", isOn: $shakeEnabled)
                    .onChange(of: shakeEnabled) { newValue in
                        AppPreferences.shakeEnabled = newValue
                        CursorShakeDetector.shared.isEnabled = newValue
                    }
                LabeledContent("Sensitivity") {
                    HStack(spacing: 8) {
                        Text("Firm")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Slider(value: $shakeSensitivity, in: 0 ... 1)
                            .frame(width: 160)
                            .onChange(of: shakeSensitivity) { newValue in
                                AppPreferences.shakeSensitivity = newValue
                                CursorShakeDetector.shared.applySensitivity(newValue)
                            }
                        Text("Gentle")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .disabled(!shakeEnabled)
            } header: {
                Text("Shake Gesture")
            } footer: {
                // The single most common first misunderstanding: shake is a
                // *mid-drag* gesture, and waving the cursor with nothing held
                // is deliberately ignored. Says what the slider does, too, in
                // the units it works in.
                Text("Shake while you're dragging something — waving the cursor on its own won't open a shelf. Right now it takes \(CursorShakeDetector.requiredReversals(forSensitivity: shakeSensitivity)) changes of direction.").settingsFooter()
            }

            Section {
                ForEach(ShakePermission.allCases) { permission in
                    let granted = permissionStates[permission] ?? false
                    LabeledContent {
                        if granted {
                            Label("Granted", systemImage: "checkmark.circle.fill")
                                .foregroundColor(.green)
                        } else {
                            Button("Grant…") {
                                permission.requestPrompt()
                                permission.openSystemSettings()
                            }
                        }
                    } label: {
                        Text(permission.displayName)
                    }
                }
                // The only way a row here can read "missing" while System
                // Settings shows the switch on: the grant is pinned to an
                // older build's code hash.
                if CodeSignature.isAdHoc, permissionStates.values.contains(false) {
                    Text(CodeSignature.adHocWarning)
                        .font(.caption)
                        .foregroundColor(.orange)
                }
            } header: {
                Text("Permissions")
            } footer: {
                Text("Shake needs both — without either, macOS silently hands it no mouse movement. The keyboard shortcut and drop targets need neither.").settingsFooter()
            }

            Section {
                Button("Open Shake Diagnostics…") {
                    ShakeDiagnosticsWindow.shared.show()
                }
            } header: {
                Text("Troubleshooting")
            } footer: {
                Text("Every stage between launch and a shelf appearing, with live counters. Start here when shake does nothing.").settingsFooter()
            }
        }
        .formStyle(.grouped)
        .onReceive(permissionPoll) { _ in
            permissionStates = Self.currentPermissionStates()
        }
    }

    private static func currentPermissionStates() -> [ShakePermission: Bool] {
        Dictionary(uniqueKeysWithValues: ShakePermission.allCases.map { ($0, $0.isTrusted) })
    }
}

extension Text {
    /// The small grey explanation under a section. On `Text` rather than a
    /// view taking a string, because the compiler only extracts literals for
    /// translation where they're given to `Text` (or `String(localized:)`)
    /// directly — a literal passed to our own initialiser was never found.
    func settingsFooter() -> some View {
        font(.caption)
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
