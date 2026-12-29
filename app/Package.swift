// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "BTUIProbe",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "BTUIProbe",
            path: "Sources/BTUIProbe",
            swiftSettings: [.unsafeFlags(["-Onone"], .when(configuration: .debug))]
        )
    ]
)
