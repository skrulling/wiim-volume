// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WiiMVolume",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "WiiMVolume",
            path: "Sources/WiiMVolume",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Carbon"),
            ]
        ),
    ]
)
