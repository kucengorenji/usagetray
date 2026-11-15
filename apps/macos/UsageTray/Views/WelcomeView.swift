import AppKit
import Combine
import SwiftUI

/// The first thing UsageTray shows: what it is, the one permission worth
/// granting, and how to open a shelf — on one page, instead of two
/// permission alerts arriving back to back with no context.
///
/// Shown once, on the first launch; the menu bar's Getting Started… brings
/// it back.
struct WelcomeView: View {
    let onOpenShelf: () -> Void
    let onDone: () -> Void

    @State private var permissionStates = Self.currentPermissionStates()
    @State private var launchAtLogin = LaunchAtLogin.isEnabled

    /// TCC sends no notifications, so the rows are re-read while the page
    /// is up — granting in System Settings ticks them without a relaunch.
    private let permissionPoll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.top, 28)
                .padding(.bottom, 22)

            VStack(spacing: 12) {
                if NotchPreferences.isEnabled {
                    step(number: 1, title: "Meet your notch") {
                        Text("Hover the notch to peek, click to open it. Drop files on it to keep them in the Tray, and see what's playing on Home.")
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                step(number: stepNumber(2), title: "Open a shelf") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text("Press")
                            Text(HotkeyDescription.current)
                                .font(.system(.body, design: .rounded).weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.1)))
                            Text("anywhere.")
                        }
                        Text("Or drag a file and give the cursor a shake, or drop it on the menu bar icon.")
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                step(number: stepNumber(3), title: "Allow the shake gesture (optional)") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(ShakePermission.allCases) { permission in
                            permissionRow(permission)
                        }
                        Text("Only shake needs these. The shortcut and the menu bar icon work without them.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                step(number: stepNumber(4), title: "Keep it around") {
                    Toggle("Open UsageTray at login", isOn: launchAtLoginBinding)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 28)

            Spacer(minLength: 20)

            HStack {
                Text(NotchPreferences.isEnabled ? "Right-click the notch for Settings." : "Settings live in the menu bar icon's menu.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Open a Shelf", action: onOpenShelf)
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 22)
        }
        .frame(width: 520, height: NotchPreferences.isEnabled ? 660 : 560)
        .onReceive(permissionPoll) { _ in
            permissionStates = Self.currentPermissionStates()
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 84, height: 84)
                .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
            Text("Welcome to UsageTray")
                .font(.system(size: 24, weight: .bold, design: .rounded))
            Text(NotchPreferences.isEnabled
                ? "Your notch, put to work: a Tray for files, what's playing, and a shelf for whatever you're dragging."
                : "A shelf for whatever you're dragging. It lives in your menu bar.")
                .foregroundColor(.secondary)
        }
        .multilineTextAlignment(.center)
    }

    /// Steps count from 1 whether or not the notch step is shown.
    private func stepNumber(_ withNotch: Int) -> Int {
        NotchPreferences.isEnabled ? withNotch : withNotch - 1
    }

    private func step(number: Int, title: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.orange))
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.headline)
                content()
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private func permissionRow(_ permission: ShakePermission) -> some View {
        let granted = permissionStates[permission] ?? false
        return HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .foregroundColor(granted ? .green : .secondary)
                .accessibilityHidden(true)
            Text(permission.displayName)
            Spacer()
            if granted {
                Text("Allowed")
                    .foregroundColor(.secondary)
            } else {
                Button("Allow…") {
                    permission.requestPrompt()
                    permission.openSystemSettings()
                }
                .controlSize(.small)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLogin },
            set: { enabled in
                guard (try? LaunchAtLogin.setEnabled(enabled)) != nil else { return }
                launchAtLogin = enabled
            }
        )
    }

    private static func currentPermissionStates() -> [ShakePermission: Bool] {
        Dictionary(uniqueKeysWithValues: ShakePermission.allCases.map { ($0, $0.isTrusted) })
    }
}

/// The window the welcome page lives in.
final class WelcomeWindow {
    static let shared = WelcomeWindow()

    /// Set once the welcome page has been seen, so it shows only on the
    /// first launch.
    static let seenKey = "hasSeenWelcome"

    static var hasBeenSeen: Bool {
        UserDefaults.standard.bool(forKey: seenKey)
    }

    private var window: NSWindow?

    /// `onOpenShelf` is the app's own way of summoning a shelf.
    func show(onOpenShelf: @escaping () -> Void) {
        if window == nil {
            let view = WelcomeView(
                onOpenShelf: { [weak self] in
                    self?.close()
                    onOpenShelf()
                },
                onDone: { [weak self] in self?.close() }
            )
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        UserDefaults.standard.set(true, forKey: Self.seenKey)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func close() {
        window?.close()
    }
}
