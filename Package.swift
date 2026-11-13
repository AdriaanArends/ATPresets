// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ATPresets",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "ATPresets", path: "Sources/ATPresets")
    ]
)
