// swift-tools-version: 6.2
// Adapted from pasrom/meeting-transcriber@f615fa3d (MIT, © 2025 pasrom).
// Jyst-local modifications (see THIRD-PARTY-NOTICES.md):
//   - platforms floor raised from .macOS(.v14) to .macOS("14.2") per SPEC §2
//     (CATapDescription / AudioHardwareCreateProcessTap need 14.2).
//   - swiftLanguageModes: [.v6] stated explicitly, matching the root package.
//   - warn-long thresholds raised from 300 ms to 1000 ms so an unrelated
//     slow type-check on a busy dev machine does not fail precheck.
import PackageDescription

// The app package's warnings-as-errors gate, with its type-check limit raised
// to 1000 ms to match upstream's app manifest (upstream's audiotap subpackage
// uses 300 ms because its only build path is upstream CI; here precheck.sh
// runs on developer machines under varying load). `treatAllWarnings(as:)` is
// what pins the manifest to tools-version 6.2; it does not exist in 6.0.
//
// One caveat, because the failure is not obvious from the error text: Xcode
// passes `-suppress-warnings` to any package it builds as a dependency, and
// that conflicts outright with the `-warnings-as-errors` below, so an
// `xcodebuild` of the app fails on this target before compiling anything.
// Build it with `SWIFT_SUPPRESS_WARNINGS=NO`, as CI's analyze job does.
// `swift build` and `swift test` are unaffected, which is every other path
// the repo uses, the release build included.
let strictSwiftSettings: [SwiftSetting] = [
    .treatAllWarnings(as: .error),
    // `unsafeFlags` is legal only because the app consumes this library by
    // path; SwiftPM rejects it in a package resolved from a URL.
    .unsafeFlags([
        "-Xfrontend", "-warn-long-function-bodies=1000",
        "-Xfrontend", "-warn-long-expression-type-checking=1000",
    ]),
    .enableUpcomingFeature("ExistentialAny"),
]

let package = Package(
    name: "AudioTapLib",
    platforms: [.macOS("14.2")],
    products: [
        .library(name: "AudioTapLib", targets: ["AudioTapLib"]),
    ],
    targets: [
        // Objective-C shim that bridges NSExceptions (e.g. from
        // installTapOnBus) into Swift-catchable NSErrors. See header.
        .target(
            name: "CExceptionCatcher",
            path: "Sources/CExceptionCatcher"
        ),
        // The microphone's IO proc and the ring it fills, in C because it runs
        // on the HAL's realtime thread. See header.
        .target(
            name: "CMicInput",
            path: "Sources/CMicInput"
        ),
        .target(
            name: "AudioTapLib",
            dependencies: ["CExceptionCatcher", "CMicInput"],
            path: "Sources",
            exclude: ["CExceptionCatcher", "CMicInput"],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "AudioTapLibTests",
            dependencies: ["AudioTapLib", "CExceptionCatcher", "CMicInput"],
            path: "Tests",
            swiftSettings: strictSwiftSettings
        ),
    ],
    swiftLanguageModes: [.v6]
)
