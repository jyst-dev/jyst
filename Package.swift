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
        .library(name: "JystAppCore", targets: ["JystAppCore"]),
        .library(name: "JystCore", targets: ["JystCore"]),
        .library(name: "JystTranscription", targets: ["JystTranscription"]),
    ],
    dependencies: [
        .package(name: "AudioTapLib", path: "Packages/AudioTap"),
        // v0.1.0 ships ASR-only. Opt out of every FluidAudio 0.17.7
        // default trait:
        //   - NemoTextProcessing — ~8 MB Rust staticlib for TTS/ITN
        //   - TTS — Kokoro / PocketTTS / LuxTTS and their G2P bundles
        //   - Diarizer — Sortformer. Enabled since PR #42/PR B (SPEC §7).
        // All JystTranscription unit-tests live in JystCoreTests on
        // purpose: @testable import JystTranscription into a test
        // target pulls `TextNormalizer.addRule` (which still binds
        // the trait-gated Rust symbols even with the trait off) into
        // the test executable's reachability set and the link fails.
        // JystCore has no FluidAudio import so its test target is
        // untouched.
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git",
            from: "0.17.7",
            traits: ["Diarizer"]
        ),
    ],
    targets: [
        .target(
            name: "JystAudio",
            dependencies: [
                .product(name: "AudioTapLib", package: "AudioTapLib")
            ],
            swiftSettings: swiftSettings
        ),
        // UI state machines that `Sources/JystApp/` hosts behind the
        // menu-bar surface. Lives in SwiftPM so the pieces are unit-
        // testable — `Sources/JystApp/` itself is Xcode-only per
        // CLAUDE.md and unreachable from `swift test`. CLAUDE.md
        // "Module boundaries" asks JystAudio to stay free of UI
        // concerns; anything that is a projection of `UIState` goes
        // here instead.
        .target(
            name: "JystAppCore",
            dependencies: ["JystAudio"],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "JystCore",
            dependencies: ["JystAudio"],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "JystTranscription",
            dependencies: [
                "JystCore",
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "JystAudioTests",
            dependencies: [
                "JystAudio",
                // CannedPCMLaneBRecorder imports AudioTapLib for
                // LiveAudioSink / LiveAudioBuffer. The import also
                // resolves transitively through JystAudio today, but
                // making it explicit guards against a future
                // toolchain that promotes transitive imports to a
                // warning (`-Werror` would fail precheck).
                .product(name: "AudioTapLib", package: "AudioTapLib"),
            ],
            resources: [
                // SPEC §16.2 scenario fixtures — committed raw PCM
                // read via Bundle.module by RecordingCoordinator-
                // ScenarioTests.
                .copy("ScenarioFixtures")
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "JystAppCoreTests",
            dependencies: ["JystAppCore"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "JystCoreTests",
            dependencies: [
                "JystCore",
                // Non-`@testable` `import JystTranscription` is fine
                // now that the FluidAudio `Diarizer` trait is on
                // (PR B for #42). Keep this as a plain `import`, not
                // `@testable` — the comment on the FluidAudio
                // dependency above still applies for TextNormalizer.
                "JystTranscription",
            ],
            resources: [
                // Opt-in diarizer smoke/glue fixtures used by
                // `DiarizerFixtureSmokeTests` (gated behind
                // `JYST_DIARIZATION_TESTS=1`). Loaded via
                // `Bundle.module`. These exercise plumbing on
                // realistic synthetic speech, NOT diarization or
                // ASR quality — DER/WER style assertions belong
                // against a proper real-speech corpus (FluidAudio
                // publishes 17.7 % DER on AMI upstream).
                .copy("Fixtures")
            ],
            swiftSettings: swiftSettings
        ),
        // Headless CLI for the ASR-quality test harness (SPEC §16).
        // Drives the full file → ASR → Markdown pipeline without any
        // menu-bar, mic, or Core Audio Tap dependency. Not part of
        // the shipped app — exists only for local quality gating.
        .executableTarget(
            name: "jyst-headless",
            dependencies: [
                "JystCore",
                "JystTranscription",
            ],
            swiftSettings: swiftSettings
        ),
        // Capture test rig (SPEC §16). Records real audio through both
        // lane recorders; run it with `scripts/capture-rig.sh`. Not part
        // of the shipped app. The checks live in CaptureRigCore so the
        // default test tier can prove they fail on a damaged recording.
        .target(
            name: "CaptureRigCore",
            swiftSettings: swiftSettings
        ),
        .executableTarget(
            name: "jyst-capture-rig",
            dependencies: ["CaptureRigCore", "JystAudio"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "CaptureRigCoreTests",
            dependencies: ["CaptureRigCore"],
            swiftSettings: swiftSettings
        ),
        // Opt-in ASR-quality tests (SPEC §16). Default `swift test`
        // skips every @Test here via `JYST_ASR_TESTS != "1"` because
        // they need the ~630 MB Parakeet model and a local corpus
        // that is deliberately not checked in. See
        // `scripts/fixture-say.sh` for a deterministic TTS fixture.
        //
        // Regular `import JystTranscription` is required — NOT
        // `@testable` — to keep the FluidAudio Rust-trait symbols
        // out of the test executable's linker reachability set
        // (same caveat as the comment on the FluidAudio dependency
        // above).
        .testTarget(
            name: "JystAsrQualityTests",
            dependencies: [
                "JystCore",
                "JystTranscription",
            ],
            swiftSettings: swiftSettings
        ),
    ],
    swiftLanguageModes: [.v6]
)
