// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Fader",
    // Core Audio process taps need macOS 14.2.
    platforms: [.macOS("14.2")],
    targets: [
        .executableTarget(
            name: "Fader",
            path: "Sources/Fader",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
