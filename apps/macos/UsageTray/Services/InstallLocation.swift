import AppKit

/// Getting UsageTray into Applications when it was opened from somewhere it
/// shouldn't live — the disk image, or Downloads.
///
/// Run from the DMG, it stops working the moment the disk is ejected, and
/// Login Items would point at a volume that isn't there next time. Most Mac
/// apps offer to move themselves on first launch; this does the same:
/// copies itself into Applications, opens that copy, quits, and the copy
/// ejects the disk image it came from.
enum InstallLocation {
    /// The argument the moved copy is opened with, naming the disk image
    /// it came from so it can eject it.
    static let ejectArgument = "--eject-installer-volume"

    /// Whether an app at `path` is somewhere it shouldn't stay.
    ///
    /// A mounted disk image, a Gatekeeper translocation (the read-only copy
    /// macOS runs a quarantined app from), or Downloads. Anywhere else —
    /// Applications, or a developer's build folder — it is left alone.
    static func shouldOfferMove(appPath path: String, home: String = NSHomeDirectory()) -> Bool {
        if path.hasPrefix("/Applications/") || path.hasPrefix(home + "/Applications/") {
            return false
        }
        return path.hasPrefix("/Volumes/")
            || path.contains("/AppTranslocation/")
            || path.hasPrefix(home + "/Downloads/")
    }

    /// The mounted volume an app path lives on, if it lives on one.
    static func volume(containing path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Volumes" else { return nil }
        return "/Volumes/\(parts[1])"
    }

    /// Asks, and moves if the answer is yes. Returns true when the app is
    /// about to quit in favour of the moved copy — the caller should stop
    /// launching.
    @discardableResult
    static func offerMoveIfNeeded() -> Bool {
        let bundle = Bundle.main.bundleURL
        guard shouldOfferMove(appPath: bundle.path) else { return false }

        let alert = NSAlert()
        alert.messageText = String(localized: "Move UsageTray to Applications?")
        alert.informativeText = String(localized: "It's running from the disk image. In Applications it keeps working after you eject the disk, and starts at login like your other apps.")
        alert.addButton(withTitle: String(localized: "Move to Applications"))
        alert.addButton(withTitle: String(localized: "Not Now"))
        alert.icon = NSApp.applicationIconImage
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return false }

        do {
            let destination = try install(bundle)
            relaunch(from: destination, ejecting: volume(containing: bundle.path))
            return true
        } catch {
            let failure = NSAlert()
            failure.messageText = String(localized: "Couldn't move UsageTray")
            failure.informativeText = String(localized: "Drag it onto Applications in the disk image window instead. (\(error.localizedDescription))")
            failure.runModal()
            return false
        }
    }

    /// Copies the app into Applications, replacing an older copy — which
    /// goes to the Trash, not away for good, and is quit first if running.
    private static func install(_ bundle: URL) throws -> URL {
        let destination = URL(fileURLWithPath: "/Applications").appendingPathComponent(bundle.lastPathComponent)
        let fileManager = FileManager.default

        if fileManager.fileExists(atPath: destination.path) {
            let identifier = Bundle.main.bundleIdentifier ?? ""
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
                where app.processIdentifier != ProcessInfo.processInfo.processIdentifier
            {
                app.terminate()
            }
            try fileManager.trashItem(at: destination, resultingItemURL: nil)
        }
        try fileManager.copyItem(at: bundle, to: destination)
        return destination
    }

    private static func relaunch(from destination: URL, ejecting volume: String?) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        if let volume {
            configuration.arguments = [ejectArgument, volume]
        }
        NSWorkspace.shared.openApplication(at: destination, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    /// In the moved copy: ejects the disk image the move was made from,
    /// once the copy that was running from it has had time to quit.
    static func ejectInstallerVolumeIfAsked(arguments: [String] = CommandLine.arguments) {
        guard let flag = arguments.firstIndex(of: ejectArgument), arguments.indices.contains(flag + 1) else { return }
        let volume = URL(fileURLWithPath: arguments[flag + 1])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: volume)
            } catch {
                Log.app.info("Left the installer disk mounted: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
