import Foundation

/// The app's name where it shows up on disk.
nonisolated enum AppIdentity {
    static let name = "UsageTray"

    /// `~/Library/Application Support/UsageTray`: shelves, the Tray, staged
    /// files and archives, next to usagetray-core's database, which uses the
    /// same folder (`platform::data_dir`).
    ///
    /// In the test host — which is this app, launched for real — a folder of
    /// its own in the temporary directory instead. Writing the real one there
    /// once left an empty `shelves.json` that a later migration then would
    /// not overwrite, and the launch sweep deleted the staged files the real
    /// one pointed at.
    static var supportFolder: URL {
        if isTestHost {
            return FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-TestHost", isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name, isDirectory: true)
    }

    /// The folder made inside a custom staging location (Settings → General).
    static let stagingFolderName = "\(name) Staging"

    static var isTestHost: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}
