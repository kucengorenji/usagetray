import Foundation

/// The app's name where it shows up on disk.
nonisolated enum AppIdentity {
    static let name = "UsageTray"

    /// `~/Library/Application Support/UsageTray`: shelves, the Tray, staged
    /// files and archives, next to usagetray-core's database, which uses the
    /// same folder (`platform::data_dir`).
    static var supportFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name, isDirectory: true)
    }

    /// The folder made inside a custom staging location (Settings → General).
    static let stagingFolderName = "\(name) Staging"
}
