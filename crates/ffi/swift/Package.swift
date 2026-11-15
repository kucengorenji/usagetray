// swift-tools-version: 6.0
// usagetray-core for Swift. Build the binary and the generated bindings first:
//   scripts/build-xcframework.sh   (from the workspace root)
import PackageDescription

let package = Package(
    name: "UsageTrayCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "UsageTrayCore", targets: ["UsageTrayCore"])
    ],
    targets: [
        .binaryTarget(name: "UsageTrayCoreFFI", path: "UsageTrayCoreFFI.xcframework"),
        .target(
            name: "UsageTrayCore",
            dependencies: ["UsageTrayCoreFFI"],
            // The generated bindings predate Swift 6's checking; the app
            // talks to them through its own main-actor model.
            swiftSettings: [.swiftLanguageMode(.v5)],
            // What rustc reports for the static library
            // (`--print native-static-libs`); a release build with LTO
            // still references all of them.
            linkerSettings: [
                .linkedFramework("Security"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
                .linkedLibrary("iconv")
            ]
        ),
        .testTarget(name: "UsageTrayCoreTests", dependencies: ["UsageTrayCore"])
    ]
)
