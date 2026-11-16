// swift-tools-version:5.9
import Foundation
import PackageDescription

// Unit tests use Swift Testing (XCTest only ships with full Xcode). With just the Command Line Tools,
// the compiler doesn't find the Testing macro plug-in by itself, so load it explicitly when present.
let testingMacros = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
let testSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: testingMacros)
    ? [.unsafeFlags(["-load-plugin-library", testingMacros])]
    : []

let package = Package(
    name: "ATPresets",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "ATPresets", path: "Sources/ATPresets"),
        .testTarget(name: "ATPresetsTests", dependencies: ["ATPresets"], path: "Tests/ATPresetsTests",
                    swiftSettings: testSettings),
    ]
)
