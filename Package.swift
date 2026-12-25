// swift-tools-version: 6.2
//
// Jyst — https://jyst.dev
//
// SwiftPM manifest for the JystAudio and JystCore libraries. The macOS
// menu bar app (JystApp, bundle id dev.jyst.Jyst) is a thin Xcode target
// that depends on this package and is intentionally not declared here.
// The Packages/AudioTap/ path-local subpackage (SPEC §5) will be added
// when the directory is vendored from pasrom/meeting-transcriber.
//
// Toolchain pins (docs/SPEC.md §2 "Swift toolchain"):
//   - swift-tools-version: 6.2
//   - platforms: .macOS("14.2") (required by Core Audio Taps)
//   - swiftLanguageModes: [.v6] (strict concurrency complete is automatic)
//   - .treatAllWarnings(as: .error) per target

import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .treatAllWarnings(as: .error),
]

let package = Package(
    name: "Jyst",
    platforms: [
        .macOS("14.2"),
    ],
    products: [
        .library(name: "JystAudio", targets: ["JystAudio"]),
        .library(name: "JystCore", targets: ["JystCore"]),
    ],
    targets: [
        .target(
            name: "JystAudio",
            swiftSettings: swiftSettings
        ),
        .target(
            name: "JystCore",
            dependencies: ["JystAudio"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "JystAudioTests",
            dependencies: ["JystAudio"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "JystCoreTests",
            dependencies: ["JystCore"],
            swiftSettings: swiftSettings
        ),
    ],
    swiftLanguageModes: [.v6]
)
