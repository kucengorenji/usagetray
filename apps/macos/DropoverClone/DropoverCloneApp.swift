import SwiftUI
import AppKit

@main
struct DropoverCloneApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            VStack(spacing: 12) {
                Text("Dropover Clone Settings")
                    .font(.headline)
                Text("Version 1.0.0 (Build 1)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            .padding()
            .frame(width: 350, height: 200)
        }
    }
}
