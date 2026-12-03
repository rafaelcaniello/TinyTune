// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "TinyTune",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "TinyTune",
            path: "Sources/TinyTune",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
