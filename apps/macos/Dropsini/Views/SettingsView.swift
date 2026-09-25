import AppKit
import SwiftUI

struct SettingsView: View {
    @State private var launchAtLoginEnabled = LaunchAtLogin.isEnabled
    @State private var launchAtLoginError: String?
    @AppStorage(VisualEffectBackground.preferenceKey) private var prefersLiquidGlass = true

    @State private var shakeEnabled = AppPreferences.shakeEnabled
    @State private var modifierTriggerEnabled = AppPreferences.modifierTriggerEnabled
    @State private var modifierTriggerKey = AppPreferences.modifierTriggerKey
    @State private var shelfPosition = AppPreferences.shelfPosition
    @State private var dropDestination = AppPreferences.dropDestination
    @State private var dragOutOperation = AppPreferences.dragOutOperation
    @State private var dropToMenuBarEnabled = AppPreferences.dropToMenuBarEnabled
    @State private var dropToNotchEnabled = AppPreferences.dropToNotchEnabled
    @State private var shakeSensitivity = AppPreferences.shakeSensitivity

    @State private var stagingPath = ShelfStagingService.resolvedRoot(override: AppPreferences.stagingDirectoryOverride).path

    @State private var permissionStates: [ShakePermission: Bool] = Self.currentPermissionStates()

    /// The onboarding alert is shown at most once and never nags again, so
    /// this pane is the standing way back to a permission that was dismissed
    /// or later revoked. Polled rather than observed: TCC has no change
    /// notification, and the window is only on screen while the user is
    /// looking at it.
    private let permissionPoll = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        TabView {
            Form {
                Section("General") {
                    Toggle("Launch at Login", isOn: launchAtLoginBinding)
                    if let launchAtLoginError {
                        Text(launchAtLoginError)
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }

                // Only offered where it exists; earlier systems have the
                // classic look and nothing to choose between.
                if VisualEffectBackground.liquidGlassAvailable {
                    Section("Appearance") {
                        Toggle("Liquid Glass Shelves", isOn: $prefersLiquidGlass)
                        Text("Shelves in the system's Liquid Glass. Turn it off for the darker, denser classic look.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Section("Hotkey") {
                    HotkeyRecorderControl()
                    Text("Click Record, then press the key combo you want.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Section("Staging Location") {
                    Text(stagingPath)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Button("Choose Folder…", action: chooseStagingFolder)
                    Text("Applies after restarting Dropsini.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("General", systemImage: "gearshape") }

            Form {
                Section("Shelf Activation") {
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

                    Text("Hold it for a moment mid-drag and a shelf opens. Unlike shake this recognises no gesture at all, so it keeps working when shake doesn't.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Toggle("Drop on the Menu Bar Icon", isOn: $dropToMenuBarEnabled)
                        .onChange(of: dropToMenuBarEnabled) { newValue in
                            AppPreferences.dropToMenuBarEnabled = newValue
                        }

                    // Hidden rather than disabled on a Mac without a notch:
                    // there's nothing to explain, the target simply can't exist.
                    if NotchGeometry.notchedScreen != nil {
                        Toggle("Drop on the Notch", isOn: $dropToNotchEnabled)
                            .onChange(of: dropToNotchEnabled) { newValue in
                                AppPreferences.dropToNotchEnabled = newValue
                                NotchDropTarget.shared.refresh()
                            }
                    }

                    Picker("Shelves appear", selection: $shelfPosition) {
                        ForEach(ShelfPosition.allCases) { position in
                            Text(position.displayName).tag(position)
                        }
                    }
                    .onChange(of: shelfPosition) { newValue in
                        AppPreferences.shelfPosition = newValue
                    }

                    Picker("Dropped files go to", selection: $dropDestination) {
                        ForEach(DropDestination.allCases) { destination in
                            Text(destination.displayName).tag(destination)
                        }
                    }
                    .onChange(of: dropDestination) { newValue in
                        AppPreferences.dropDestination = newValue
                    }

                    Text(dropDestination.explanation)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section("Dragging Out") {
                    Picker("Dragging an item out", selection: $dragOutOperation) {
                        ForEach(DragOutOperation.allCases) { operation in
                            Text(operation.displayName).tag(operation)
                        }
                    }
                    .onChange(of: dragOutOperation) { newValue in
                        AppPreferences.dragOutOperation = newValue
                    }

                    Text("Hold ⌘ while you start a drag to do the opposite just that once. Hold ⇧ to keep the shelf open afterwards.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Shelves", systemImage: "square.stack.3d.up") }

            Form {
                Section("Shake Gesture") {
                    Toggle("Shake to Summon Shelf", isOn: $shakeEnabled)
                        .onChange(of: shakeEnabled) { newValue in
                            AppPreferences.shakeEnabled = newValue
                            CursorShakeDetector.shared.isEnabled = newValue
                        }

                    // The single most common first misunderstanding: shake is a
                    // *mid-drag* gesture, and waving the cursor with nothing held
                    // is deliberately ignored. It was only ever said in a code
                    // comment.
                    Text("Shake while you're dragging something. Waving the cursor on its own won't open a shelf.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Sensitivity")
                            Spacer()
                            // Says what the slider actually does, in the units it
                            // works in. It spent its whole life until now mapped
                            // onto a threshold nothing could feel.
                            Text("\(CursorShakeDetector.requiredReversals(forSensitivity: shakeSensitivity)) direction changes")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Slider(value: $shakeSensitivity, in: 0 ... 1)
                            .onChange(of: shakeSensitivity) { newValue in
                                AppPreferences.shakeSensitivity = newValue
                                CursorShakeDetector.shared.applySensitivity(newValue)
                            }
                            .disabled(!shakeEnabled)
                    }
                }

                Section("Permissions") {
                    ForEach(ShakePermission.allCases) { permission in
                        HStack {
                            Image(systemName: (permissionStates[permission] ?? false) ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundColor((permissionStates[permission] ?? false) ? .green : .orange)
                                .accessibilityLabel((permissionStates[permission] ?? false) ? "Granted" : "Missing")
                            Text(permission.displayName)
                            Spacer()
                            if permissionStates[permission] != true {
                                Button("Grant…") {
                                    permission.requestPrompt()
                                    permission.openSystemSettings()
                                }
                            }
                        }
                    }
                    Text("The shake gesture needs both — it's a CGEventTap, which stays silently inert while either is missing. The hotkey needs neither.")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    // The only way a row here can read "missing" while System
                    // Settings shows the switch on: the grant is pinned to an
                    // older build's code hash. Shown alongside the rows, since
                    // that's exactly where the contradiction is noticed.
                    if CodeSignature.isAdHoc, permissionStates.values.contains(false) {
                        Text(CodeSignature.adHocWarning)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                }

                Section("Diagnostics") {
                    Button("Shake Diagnostics…", action: openShakeDiagnostics)
                    Text("Every stage between launch and a shelf appearing, with live counters. Start here when shake does nothing.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Shake", systemImage: "hand.wave") }

            AutomationSettings()
                .tabItem { Label("Automation", systemImage: "bolt") }

            ExcludedAppsSettings()
                .tabItem { Label("Excluded Apps", systemImage: "nosign") }
        }
        // Tabs rather than one long form: it had grown to eight sections in
        // a 620pt column, and the newest settings were a scroll away from
        // anyone who opened the window to find them.
        .frame(width: 540, height: 560)
        .onReceive(permissionPoll) { _ in
            permissionStates = Self.currentPermissionStates()
        }
    }

    private static func currentPermissionStates() -> [ShakePermission: Bool] {
        Dictionary(uniqueKeysWithValues: ShakePermission.allCases.map { ($0, $0.isTrusted) })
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

    /// Its own window rather than another section here: it polls twice a
    /// second and is only useful while something is actually wrong.
    private func openShakeDiagnostics() {
        ShakeDiagnosticsWindow.shared.show()
    }

    private func chooseStagingFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose where Dropsini stages shelf items"

        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            AppPreferences.stagingDirectoryOverride = url
            stagingPath = ShelfStagingService.resolvedRoot(override: url).path
        }
    }
}
