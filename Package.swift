// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "meetfacts",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.3.0"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.15.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.0"),
    ],
    targets: [
        .executableTarget(
            name: "meetfacts",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            exclude: ["Info.plist", "PrivacyInfo.xcprivacy"],
            // Stated explicitly rather than inherited from the tools version:
            // strict concurrency is the check that turns a wrong-actor bug
            // into a compile error instead of a SIGTRAP at launch.
            swiftSettings: [.swiftLanguageMode(.v6)],
            linkerSettings: [
                // Embed Info.plist into the binary so TCC can attribute the
                // system-audio-capture permission to meetfacts itself when it
                // runs as a LaunchAgent (no .app bundle to carry a plist).
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/meetfacts/Info.plist",
                    // The privacy manifest rides along the same way, so
                    // `meetfacts bundle` from any build puts it in Resources
                    // (`Install.privacyManifest`).
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__privacy_info",
                    "-Xlinker", "Sources/meetfacts/PrivacyInfo.xcprivacy",
                ]),
            ]
        ),
    ]
)
