// SPEC §16.2 scenario tier. Covers the microphone choice in the three
// Phase 2d AirPods scenarios. Nothing here records real audio: that is
// the capture rig's job (SPEC §16.6).
//
// Scope: fixture PCM → lane recorder fake → on-disk byte formats;
// scripted `AudioRouting` → `MicDeviceSelection` → picker decision.
// No ASR, no UI, no CoreAudio — those live in SPEC §16.3's opt-in
// ASR-quality tests and in manual smoke respectively.
//
// Full coordinator-driven integration (tapPrimary → runStartFlow →
// recording → tapPrimary → runStopFlow → session files) is deferred:
// `RecordingCoordinator` lives in `Sources/JystApp/` which is only
// compiled by Xcode (CLAUDE.md), not SwiftPM, so coordinator-level
// end-to-end scenarios need an XCUITest target. Covered in a
// follow-up. What this file exercises today — the DI seams and the
// §6.5 picker — is the audio-layer half of the integration.

import CoreAudio
import Foundation
import Testing

@testable import JystAudio

@Suite("Scenario harness — SPEC §16.2")
struct RecordingCoordinatorScenarioTests {
    // MARK: - Fixtures loaded via Bundle.module (SwiftPM resources)

    private static func fixtureURL(_ name: String) -> URL {
        guard
            let url = Bundle.module.url(
                forResource: name, withExtension: "pcm",
                subdirectory: "ScenarioFixtures")
        else {
            fatalError("Missing fixture: \(name).pcm — run scripts/seed-scenarios.sh")
        }
        return url
    }

    // MARK: - Devices

    private static let macbookMic = AudioRouteDetection.Device(
        id: 10, uid: "BuiltInMicrophoneDevice",
        name: "MacBook Pro Microphone", transport: .builtIn,
        inputChannelCount: 1
    )
    private static let macbookSpeakers = AudioRouteDetection.Device(
        id: 11, uid: "BuiltInSpeakerDevice",
        name: "MacBook Pro Speakers", transport: .builtIn,
        inputChannelCount: 0
    )
    private static let airpodsBoth = AudioRouteDetection.Device(
        id: 30, uid: "AirPodsPro-ABCD",
        name: "Mac's AirPods", transport: .bluetooth,
        inputChannelCount: 1
    )

    // MARK: - Lane A canned-recorder round-trip

    @Test("CannedPCMLaneARecorder writes Int16 LE at the fixture's byte count")
    func cannedLaneAWritesFixtureBytes() async throws {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("scenario-laneA-\(UUID()).pcm")
        defer { try? FileManager.default.removeItem(at: temp) }

        let recorder = CannedPCMLaneARecorder(
            fixture: Self.fixtureURL("mic-voice"),
            outputURL: temp
        )
        let receivedSampleCount = Counter()
        recorder.onInputBuffer = { buffer in
            receivedSampleCount.add(buffer.count)
        }
        try recorder.start()
        await recorder.pumpFinished.wait()
        let result = try recorder.stop()

        let fixtureBytes = try Data(contentsOf: Self.fixtureURL("mic-voice")).count
        #expect(result.bytesWritten == fixtureBytes)
        #expect(result.finalURL == temp)
        #expect(receivedSampleCount.value == fixtureBytes / MemoryLayout<Int16>.size)
    }

    // MARK: - Lane B canned-recorder round-trip

    @Test("CannedPCMLaneBRecorder writes Float32 LE and fires liveSink")
    func cannedLaneBWritesFloat32() async throws {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("scenario-laneB-\(UUID()).pcm")
        defer { try? FileManager.default.removeItem(at: temp) }

        let recorder = CannedPCMLaneBRecorder(
            fixture: Self.fixtureURL("system-voice"),
            outputURL: temp
        )
        let liveSinkCalls = Counter()
        recorder.liveSink = { _ in liveSinkCalls.add(1) }
        try recorder.start()
        await recorder.pumpFinished.wait()
        recorder.stop()

        let fixtureSampleCount =
            try Data(contentsOf: Self.fixtureURL("system-voice")).count
            / MemoryLayout<Int16>.size
        let writtenBytes =
            try FileManager.default.attributesOfItem(atPath: temp.path)[
                .size] as? Int ?? 0
        #expect(writtenBytes == fixtureSampleCount * MemoryLayout<Float>.size)
        #expect(liveSinkCalls.value > 0)
    }

    @Test("CannedPCMLaneBRecorder propagates SAR-denied injection")
    func cannedLaneBSarDeniedThrows() async throws {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("scenario-laneB-sar-\(UUID()).pcm")
        defer { try? FileManager.default.removeItem(at: temp) }

        let recorder = CannedPCMLaneBRecorder(
            fixture: Self.fixtureURL("system-voice"),
            outputURL: temp,
            throwOnStart: SystemAudioRecorder.Error.systemAudioRecordingDenied
        )
        #expect(throws: SystemAudioRecorder.Error.systemAudioRecordingDenied) {
            try recorder.start()
        }
    }

    // MARK: - AudioRouting / MicDeviceSelection end-to-end

    @Test("Baseline scenario: built-in mic default → .defaultIsSafe through injected routing")
    func routingBaseline() {
        let routing = Self.routingWith(
            defaultInput: Self.macbookMic,
            defaultOutput: Self.macbookSpeakers,
            inputs: [Self.macbookMic]
        )
        let selection = Self.runPickerThrough(routing)
        #expect(selection?.reason == .defaultIsSafe)
        #expect(selection?.selectedInput.id == Self.macbookMic.id)
    }

    @Test("AirPods scenario: same-UID BT → picker overrides to built-in via injected routing")
    func routingAirPodsOverride() {
        let routing = Self.routingWith(
            defaultInput: Self.airpodsBoth,
            defaultOutput: Self.airpodsBoth,
            inputs: [Self.airpodsBoth, Self.macbookMic]
        )
        let selection = Self.runPickerThrough(routing)
        #expect(selection?.reason == .preferredBuiltInForBluetoothHeadset)
        #expect(selection?.selectedInput.id == Self.macbookMic.id)
    }

    @Test("Headless scenario: only BT input → .noBuiltInFallbackAvailable, record anyway")
    func routingHeadlessMac() {
        let routing = Self.routingWith(
            defaultInput: Self.airpodsBoth,
            defaultOutput: Self.airpodsBoth,
            inputs: [Self.airpodsBoth]
        )
        let selection = Self.runPickerThrough(routing)
        #expect(selection?.reason == .noBuiltInFallbackAvailable)
        #expect(selection?.selectedInput.id == Self.airpodsBoth.id)
    }

    // MARK: - Helpers

    private static func routingWith(
        defaultInput: AudioRouteDetection.Device,
        defaultOutput: AudioRouteDetection.Device?,
        inputs: [AudioRouteDetection.Device]
    ) -> AudioRouting {
        // Pack the devices behind the same closures the coordinator
        // calls — this is what `resolvePreferredInputDeviceUID`
        // invokes. `describe` dispatches on ID. Build the lookup so
        // that same-ID input + output (the AirPods scenario) just
        // overwrite into a single entry rather than trap on a
        // duplicate key.
        var devicesByID: [AudioDeviceID: AudioRouteDetection.Device] = [:]
        for input in inputs { devicesByID[input.id] = input }
        if let defaultOutput { devicesByID[defaultOutput.id] = defaultOutput }
        // Capture as `let` so Swift 6 is happy about the sendable
        // closure semantics (no shared mutable state).
        let frozenDevices = devicesByID
        return AudioRouting(
            defaultInputDevice: { defaultInput.id },
            defaultOutputDevice: {
                if let defaultOutput { return defaultOutput.id }
                throw AudioRouteDetection.Error.noDefaultDevice
            },
            allInputDevices: { inputs },
            describe: { id, _ in
                guard let device = frozenDevices[id] else {
                    throw AudioRouteDetection.Error.noDefaultDevice
                }
                return device
            }
        )
    }

    /// Runs the same four `AudioRouting` reads + `MicDeviceSelection.select`
    /// call that `RecordingCoordinator.resolvePreferredInputDeviceUID`
    /// does. Mirrors production behavior so the scenarios here
    /// really exercise the §6.5 picker path end-to-end.
    private static func runPickerThrough(_ routing: AudioRouting)
        -> MicDeviceSelection.Selection?
    {
        do {
            let defaultInputID = try routing.defaultInputDevice()
            let defaultInput = try routing.describe(defaultInputID, 1)
            let defaultOutput: AudioRouteDetection.Device? =
                (try? routing.defaultOutputDevice()).flatMap {
                    try? routing.describe($0, 0)
                }
            let availableInputs = (try? routing.allInputDevices()) ?? [defaultInput]
            return MicDeviceSelection.select(
                defaultInput: defaultInput,
                defaultOutput: defaultOutput,
                availableInputs: availableInputs
            )
        } catch {
            return nil
        }
    }
}

/// Lock-guarded counter — the canned recorders pump on a detached
/// Task, and Swift 6 strict concurrency correctly refuses `var +=`
/// across those boundaries. A reference-typed counter sidesteps the
/// capture-semantics issue without needing an actor.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Int = 0
    var value: Int { lock.withLock { _value } }
    func add(_ amount: Int) { lock.withLock { _value += amount } }
}
