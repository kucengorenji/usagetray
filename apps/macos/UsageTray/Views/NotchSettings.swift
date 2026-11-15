import SwiftUI

extension NotchDisplayMode {
    var displayName: String {
        switch self {
        case .automatic: String(localized: "The main display and any with a notch")
        case .mainDisplay: String(localized: "The main display")
        case .allDisplays: String(localized: "Every display")
        }
    }
}

/// Settings → Notch: where it shows, how it opens, and what it shows.
struct NotchSettings: View {
    @State private var isEnabled = NotchPreferences.isEnabled
    @State private var displayMode = NotchPreferences.displayMode
    @State private var opensOnHover = NotchPreferences.behaviour.opensOnHover
    @State private var gesturesEnabled = NotchPreferences.behaviour.gesturesEnabled
    @State private var hapticsEnabled = NotchPreferences.behaviour.hapticsEnabled
    @State private var hidesInFullscreen = NotchPreferences.hidesInFullscreen
    @State private var mediaEnabled = NotchPreferences.mediaEnabled
    @State private var prefersYouTubeMusic = NotchPreferences.prefersYouTubeMusic
    @State private var showsMenuBarIcon = NotchPreferences.showsMenuBarIcon
    @State private var appearance = NotchPreferences.appearance

    private var app: AppDelegate? {
        AppDelegate.shared
    }

    var body: some View {
        Form {
            Section {
                Toggle("Use the Notch", isOn: $isEnabled)
                    .onChange(of: isEnabled) { _, newValue in
                        NotchPreferences.isEnabled = newValue
                        app?.notch.refresh()
                        NotchDropTarget.shared.refresh()
                        showsMenuBarIcon = NotchPreferences.showsMenuBarIcon
                        app?.applyMenuBarIconVisibility()
                    }
                Picker("Show On", selection: $displayMode) {
                    ForEach(NotchDisplayMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .disabled(!isEnabled)
                .onChange(of: displayMode) { _, newValue in
                    NotchPreferences.displayMode = newValue
                    app?.notch.refresh()
                }
                Toggle("Hide in Full Screen", isOn: $hidesInFullscreen)
                    .disabled(!isEnabled)
                    .onChange(of: hidesInFullscreen) { _, newValue in
                        NotchPreferences.hidesInFullscreen = newValue
                        app?.notch.updateVisibility()
                    }
            } footer: {
                Text("The Tray and what's playing live in the notch. On a display without one, a notch shaped like the MacBook's is drawn at the top and works the same. Off, dropping on the notch opens a shelf, as before.").settingsFooter()
            }

            Section {
                Picker("Appearance", selection: $appearance) {
                    Text("Liquid Glass").tag(NotchAppearance.liquidGlass)
                    Text("Classic").tag(NotchAppearance.classic)
                }
                .pickerStyle(.segmented)
                .onChange(of: appearance) { _, newValue in
                    NotchPreferences.appearance = newValue
                    app?.notch.applyAppearance()
                }
            } header: {
                Text("Look")
            } footer: {
                Text("Liquid Glass shows what's behind the open notch through dark glass; Classic is solid black. Closed, the notch is black either way, so it blends into the hardware.").settingsFooter()
            }
            .disabled(!isEnabled)

            Section {
                Picker("Open With", selection: $opensOnHover) {
                    Text("A click (hovering peeks)").tag(false)
                    Text("Hovering").tag(true)
                }
                Toggle("Swipe to Open and Close", isOn: $gesturesEnabled)
                Toggle("Haptic Feedback", isOn: $hapticsEnabled)
            } header: {
                Text("Opening")
            } footer: {
                Text("Two fingers down on the notch opens it, up closes it; left and right over the player skip tracks. Dragging a file to the notch always opens the Tray.").settingsFooter()
            }
            .disabled(!isEnabled)
            .onChange(of: opensOnHover) { _, _ in saveBehaviour() }
            .onChange(of: gesturesEnabled) { _, _ in saveBehaviour() }
            .onChange(of: hapticsEnabled) { _, _ in saveBehaviour() }

            Section {
                Toggle("Show What's Playing", isOn: $mediaEnabled)
                    .onChange(of: mediaEnabled) { _, newValue in
                        NotchPreferences.mediaEnabled = newValue
                        app?.notch.applyMediaEnabled()
                    }
                Toggle("Prefer YouTube Music", isOn: $prefersYouTubeMusic)
                    .disabled(!mediaEnabled)
                    .onChange(of: prefersYouTubeMusic) { _, newValue in
                        NotchPreferences.prefersYouTubeMusic = newValue
                        app?.notch.media.applyYouTubeMusicPreference()
                    }
                if prefersYouTubeMusic, let media = app?.notch.media {
                    YouTubeMusicStatusRow(media: media)
                }
            } header: {
                Text("Media")
            } footer: {
                Text("Music and video from any app, with its controls on the Home tab and its cover in the closed notch. While the YouTube Music app (installed from Chrome) is open, the notch shows it, playing or paused, and its controls go to YouTube Music, even if a YouTube video played more recently.").settingsFooter()
            }
            .disabled(!isEnabled)

            Section {
                Toggle("Show Icon in Menu Bar", isOn: $showsMenuBarIcon)
                    .disabled(!isEnabled)
                    .onChange(of: showsMenuBarIcon) { _, newValue in
                        NotchPreferences.showsMenuBarIcon = newValue
                        app?.applyMenuBarIconVisibility()
                    }
            } header: {
                Text("Menu Bar")
            } footer: {
                Text("Without it, right-click the notch for Settings. It stays while the notch is off.").settingsFooter()
            }
        }
        .formStyle(.grouped)
    }

    private func saveBehaviour() {
        NotchPreferences.behaviour = NotchBehaviour(
            opensOnHover: opensOnHover,
            gesturesEnabled: gesturesEnabled,
            hapticsEnabled: hapticsEnabled
        )
        app?.notch.applyBehaviour()
    }
}

/// YouTube Music's buttons are pressed through Accessibility — the same
/// permission shake uses. Shown only while it is missing.
private struct YouTubeMusicStatusRow: View {
    let media: MediaModel
    @State private var trusted = YouTubeMusicControl.isTrusted

    var body: some View {
        if !trusted {
            LabeledContent {
                Button("Open Settings") {
                    AccessibilityPermission.requestPrompt()
                    AccessibilityPermission.openSystemSettings()
                }
            } label: {
                Text("Allow Accessibility to control YouTube Music")
                Text("Privacy & Security → Accessibility").font(.caption).foregroundStyle(.secondary)
            }
            .onAppear { trusted = YouTubeMusicControl.isTrusted }
        }
    }
}
