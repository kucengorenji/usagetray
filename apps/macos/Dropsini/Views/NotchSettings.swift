import SwiftUI

extension NotchDisplayMode {
    var displayName: String {
        switch self {
        case .notchedDisplays: String(localized: "Displays with a notch")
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
                Text("The Tray and what's playing live in the notch. On a display without one, a small black pill at the top stands in for it. Off, dropping on the notch opens a shelf, as before.").settingsFooter()
            }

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
                Text("Music and video from any app, with its controls on the Home tab and its cover in the closed notch. While YouTube Music is open in Chrome, Brave or Edge, the notch shows and controls it, even if a YouTube video played more recently.").settingsFooter()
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

/// What YouTube Music needs that it doesn't have yet, if anything.
private struct YouTubeMusicStatusRow: View {
    let media: MediaModel

    var body: some View {
        switch media.youtubeMusicStatus {
        case .ok, .idle:
            EmptyView()
        case .notAuthorized:
            LabeledContent {
                Button("Open Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
                }
            } label: {
                Text("Allow Dropsini to control your browser")
                Text("Privacy & Security → Automation").font(.caption).foregroundStyle(.secondary)
            }
        case .javascriptDisabled:
            LabeledContent {
                EmptyView()
            } label: {
                Text("Turn on JavaScript from Apple Events")
                Text("In your browser: View → Developer → Allow JavaScript from Apple Events").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
