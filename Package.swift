// swift-tools-version: 6.2
//
// Jyst — https://jyst.dev
//
// SwiftPM manifest for the JystAudio and JystCore libraries. The macOS
// menu bar app (JystApp, bundle id dev.jyst.Jyst) is a thin Xcode target
// that depends on this package and is intentionally not declared here.
//
// Packages/AudioTap/ is a path-local SwiftPM subpackage vendored from
// pasrom/meeting-transcriber (SPEC §5, §14.2). See
// THIRD-PARTY-NOTICES.md for the pinned commit and license.
//
// Toolchain pins (docs/SPEC.md §2 "Swift toolchain"):
//   - swift-tools-version: 6.2
//   - platforms: .macOS("14.2") (required by Core Audio Taps)
//   - swiftLanguageModes: [.v6] (strict concurrency complete is automatic)
//   - .treatAllWarnings(as: .error) per target

import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .treatAllWarnings(as: .error)
]

let package = Package(
    name: "Jyst",
    platforms: [
        .macOS("14.2")
    ],
    products: [
        .library(name: "JystAudio", targets: ["JystAudio"]),
        .library(name: "JystCore", targets: ["JystCore"]),
    ],
    dependencies: [
        .package(name: "AudioTapLib", path: "Packages/AudioTap")
    ],
    targets: [
        .target(
            name: "JystAudio",
            dependencies: [
                .product(name: "AudioTapLib", package: "AudioTapLib")
            ],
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
