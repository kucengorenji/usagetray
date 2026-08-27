// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DropoverClone",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(
            name: "DropoverClone",
            targets: ["DropoverClone"]
        )
    ],
    targets: [
        .executableTarget(
            name: "DropoverClone",
            path: "DropoverClone",
            exclude: ["Info.plist"]
        )
    ]
)
