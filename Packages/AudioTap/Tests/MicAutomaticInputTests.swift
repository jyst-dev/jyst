// Jyst-local addition, not part of pasrom/meeting-transcriber (see THIRD-PARTY-NOTICES.md).
@testable import AudioTapLib
@preconcurrency import AVFoundation
import CoreAudio
import os
import XCTest

/// The app's rule for the microphone while none is configured (issue #75 in
/// Jyst). The handler and the session are the real ones, only the devices are
/// scripted. The rule here is Jyst's in short: not the headset's microphone
/// while the headset plays the sound or another microphone is in use, if there
/// is another one.
@MainActor
final class MicAutomaticInputTests: XCTestCase {
    private typealias Device = ScriptedInputHAL
    private nonisolated static let usb: AudioDeviceID = 70

    /// The system's default devices, and who listens for them.
    private final class Route: Sendable {
        struct State {
            var input = ScriptedInputHAL.builtIn
            var headsetPlays = false
            var hasBuiltIn = true
            var hasUSB = false
            var isUnreadable = false
            var onInput: (@Sendable () -> Void)?
            var onOutput: (@Sendable () -> Void)?
            var onDevices: (@Sendable () -> Void)?
        }

        let state = OSAllocatedUnfairLock(initialState: State())

        var isWatched: Bool {
            state.withLock { $0.onInput != nil || $0.onOutput != nil || $0.onDevices != nil }
        }

        func listen(_ path: any WritableKeyPath<State, (@Sendable () -> Void)?> & Sendable)
            -> @Sendable (@escaping @Sendable () -> Void) -> (@Sendable () -> Void)? {
            { block in
                self.state.withLock { $0[keyPath: path] = block }
                return { self.state.withLock { $0[keyPath: path] = nil } }
            }
        }

        var registrar: DefaultInputListenerRegistrar {
            DefaultInputListenerRegistrar(
                add: listen(\.onInput),
                readDefaultInputUID: { self.state.withLock { "uid-\($0.input)" } },
                addDeviceList: listen(\.onDevices),
            )
        }

        /// As `LaneAInputChoice` in Jyst.
        var rule: MicAutomaticInput.Rule {
            { current, unusable in
                self.state.withLock { state in
                    if state.isUnreadable { return nil }
                    let headset = "uid-\(ScriptedInputHAL.headset)"
                    let input = "uid-\(state.input)"
                    let others = [
                        state.hasBuiltIn ? "uid-\(ScriptedInputHAL.builtIn)" : nil,
                        state.hasUSB ? "uid-\(MicAutomaticInputTests.usb)" : nil,
                    ].compactMap(\.self).filter { !unusable.contains($0) }
                    if input == headset, let current, others.contains(current) { return current }
                    if input != headset || !state.headsetPlays, !unusable.contains(input) { return input }
                    return others.first ?? (input != headset || unusable.contains(headset) ? nil : headset)
                }
            }
        }
    }

    private let device = ScriptedInputHAL()
    private let route = Route()
    private var url = URL(fileURLWithPath: "/dev/null")

    override func setUp() async throws {
        try await super.setUp()
        url = FileManager.default.temporaryDirectory.appendingPathComponent("mic-automatic-\(UUID().uuidString).wav")
        // The UIDs a scripted device describes itself with.
        for id in [Device.builtIn, Device.headset] {
            device.reconnect(id, as: "uid-\(id)")
        }
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: url)
        try await super.tearDown()
    }

    private func start(_ uid: String? = nil, withRule: Bool = true) throws -> MicCaptureHandler {
        let device = device
        // The scripted devices, and a USB microphone with the built-in one's format.
        var hal = device.hal
        let configuration = hal.configuration
        hal.configuration = { id in
            guard id == Self.usb else { return configuration(id) }
            return MicEngineConfiguration(deviceID: id, sampleRate: 48000, channelCount: 1)
        }
        let scripted = hal
        let makeSession: () -> any MicEngineSessionProviding = {
            MicInputSession(hal: scripted, events: device.events)
        }
        let handler = MicCaptureHandler(
            outputURL: url, sessionFactory: makeSession, inputListenerRegistrar: route.registrar,
        )
        handler.startSeams.resolveDeviceID = device.hal.deviceForUID
        handler.deviceReturn.interval = 0.05
        handler.deviceReturn.isReady = { MicInputSession.isReady(uid: $0, hal: scripted) }
        handler.automaticInput.isReady = { MicInputSession.isReady(uid: $0, hal: scripted) }
        handler.automaticInput.lookInterval = 0.05
        handler.automaticInput.observeDefaultOutput = route.listen(\.onOutput)
        if withRule { handler.automaticInputDeviceUID = route.rule }
        try handler.start(deviceUID: uid)
        return handler
    }

    private func setInput(_ id: AudioDeviceID) {
        device.setDefaultInput(id)
        route.state.withLock { state in
            state.input = id
            return state.onInput
        }?()
    }

    private func setHeadsetPlays(_ plays: Bool) {
        route.state.withLock { state in
            state.headsetPlays = plays
            return state.onOutput
        }?()
    }

    private func connectUSB() {
        route.state.withLock { $0.hasUSB = true }
        device.reconnect(Self.usb, as: "uid-\(Self.usb)")
    }

    private func wait(_ timeout: TimeInterval = 5, until done: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while !done(), Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        return done()
    }

    /// Long enough for a change to be acted on, had it been going to be.
    private func settle() {
        _ = wait(MicAutomaticInput.settleTime + 0.4) { false }
    }

    private func isOn(_ id: AudioDeviceID, _ handler: MicCaptureHandler) -> Bool {
        handler.isRecording && handler.session.boundInputDevice?.uid == "uid-\(id)"
    }

    private var opened: [AudioDeviceID] {
        device.calls.compactMap { if case let .start(id) = $0 { id } else { nil } }
    }

    // MARK: - A headset connects

    func testAHeadsetThatConnectsLeavesTheMicrophoneRunning() throws {
        let handler = try start()
        defer { handler.stop() }

        setHeadsetPlays(true)
        setInput(Device.headset)
        settle()

        XCTAssertEqual(opened, [Device.builtIn], "neither the headset opened nor the microphone reopened")
        XCTAssertTrue(isOn(Device.builtIn, handler))
    }

    /// Between the two changes the headset's microphone looks safe.
    func testTheInputMovingFirstDoesNotOpenTheHeadset() throws {
        let handler = try start()
        defer { handler.stop() }

        setInput(Device.headset)
        _ = wait(0.05) { false }
        setHeadsetPlays(true)
        settle()

        XCTAssertEqual(opened, [Device.builtIn])
    }

    /// The headset records already, and then the sound moves to it as well.
    func testTheOutputMovingToTheHeadsetLeavesItsMicrophone() throws {
        device.setDefaultInput(Device.headset)
        route.state.withLock { $0.input = Device.headset }
        let handler = try start()
        defer { handler.stop() }
        XCTAssertTrue(isOn(Device.headset, handler), "its microphone alone is fine at the start")

        setHeadsetPlays(true)

        XCTAssertTrue(wait { isOn(Device.builtIn, handler) })
    }

    /// The same change, while the headset is still being opened: nothing may
    /// be restarted then, so it is looked at after.
    func testAChangeWhileAnAttemptIsOutIsNotLost() throws {
        device.setDefaultInput(Device.headset)
        route.state.withLock { $0.input = Device.headset }
        let route = route
        device.whileStarting { route.state.withLock { $0.headsetPlays = true } }

        let handler = try start()
        defer { handler.stop() }

        XCTAssertTrue(wait { opened.contains(Device.headset) && isOn(Device.builtIn, handler) })
    }

    // MARK: - What still follows the system

    func testAnotherMicrophoneIsFollowed() throws {
        let handler = try start()
        defer { handler.stop() }
        connectUSB()

        setInput(Self.usb)

        XCTAssertTrue(wait { isOn(Self.usb, handler) })
    }

    /// The rule named the microphone in use, which must not hold it there.
    func testAnotherMicrophoneIsFollowedAfterTheRuleChose() throws {
        device.setDefaultInput(Device.headset)
        route.state.withLock { $0.input = Device.headset; $0.headsetPlays = true }
        let handler = try start()
        defer { handler.stop() }
        XCTAssertTrue(isOn(Device.builtIn, handler), "the rule applies at the start")
        connectUSB()

        setInput(Self.usb)

        XCTAssertTrue(wait { isOn(Self.usb, handler) })
    }

    func testTheHeadsetGoingAwayLeavesTheMicrophoneRunning() throws {
        device.setDefaultInput(Device.headset)
        route.state.withLock { $0.input = Device.headset; $0.headsetPlays = true }
        let handler = try start()
        defer { handler.stop() }

        setHeadsetPlays(false)
        setInput(Device.builtIn)
        settle()

        XCTAssertEqual(opened, [Device.builtIn])
    }

    func testAHeadsetThatIsTheOnlyMicrophoneIsRecorded() throws {
        let handler = try start()
        defer { handler.stop() }
        route.state.withLock { $0.hasBuiltIn = false }

        setHeadsetPlays(true)
        setInput(Device.headset)

        XCTAssertTrue(wait { isOn(Device.headset, handler) })
    }

    /// Without a rule the system default is followed, as upstream does.
    func testWithoutARuleTheHeadsetIsFollowed() throws {
        let handler = try start(withRule: false)
        defer { handler.stop() }

        setHeadsetPlays(true)
        setInput(Device.headset)

        XCTAssertTrue(wait { isOn(Device.headset, handler) })
    }

    // MARK: - A configured microphone

    func testAConfiguredMicrophoneIsKept() throws {
        connectUSB()
        let handler = try start("uid-\(Self.usb)")
        defer { handler.stop() }

        setHeadsetPlays(true)
        setInput(Device.headset)
        settle()

        XCTAssertEqual(opened, [Self.usb])
    }

    /// Unplugged with the headset on: the rule decides until it is back.
    func testAConfiguredMicrophoneThatGoesAwayIsReplacedByTheRules() throws {
        connectUSB()
        device.setDefaultInput(Device.headset)
        route.state.withLock { $0.input = Device.headset; $0.headsetPlays = true }
        let handler = try start("uid-\(Self.usb)")
        defer { handler.stop() }

        device.disconnect(Self.usb)
        XCTAssertTrue(wait { isOn(Device.builtIn, handler) })
        XCTAssertFalse(opened.contains(Device.headset))

        device.reconnect(Self.usb, as: "uid-\(Self.usb)")
        XCTAssertTrue(wait { isOn(Self.usb, handler) })
    }

    /// It is there but another process holds it: still not the headset.
    func testAConfiguredMicrophoneThatDoesNotOpenIsReplacedByTheRules() throws {
        connectUSB()
        device.refuseToOpen(Self.usb)
        device.setDefaultInput(Device.headset)
        route.state.withLock { $0.input = Device.headset; $0.headsetPlays = true }

        let handler = try start("uid-\(Self.usb)")
        defer { handler.stop() }

        XCTAssertTrue(isOn(Device.builtIn, handler))
        XCTAssertFalse(opened.contains(Device.headset))
    }

    // MARK: - The rule's microphone fails

    /// Held by another process, say. The headset is better than no track.
    func testARulesMicrophoneThatDoesNotOpenFallsBackToTheDefault() throws {
        device.setDefaultInput(Device.headset)
        route.state.withLock { $0.input = Device.headset; $0.headsetPlays = true }
        device.refuseToOpen(Device.builtIn)

        let handler = try start()
        defer { handler.stop() }
        settle()

        XCTAssertTrue(isOn(Device.headset, handler))
        XCTAssertEqual(opened, [Device.builtIn, Device.headset], "it was tried once")
    }

    /// The lid closes with the headset on, and opens again.
    func testTheRulesMicrophoneIsTakenAgainWhenItIsBack() throws {
        device.setDefaultInput(Device.headset)
        route.state.withLock { $0.input = Device.headset; $0.headsetPlays = true }
        let handler = try start()
        defer { handler.stop() }
        route.state.withLock { $0.hasBuiltIn = false }
        device.disconnect(Device.builtIn)
        XCTAssertTrue(wait { isOn(Device.headset, handler) })

        device.reconnect(Device.builtIn, as: "uid-\(Device.builtIn)")
        route.state.withLock { state in
            state.hasBuiltIn = true
            return state.onDevices
        }?()

        XCTAssertTrue(wait { isOn(Device.builtIn, handler) })
    }

    /// The devices cannot be read for a moment. That is no reason to move.
    func testAFailedReadKeepsTheMicrophoneAndIsRepeated() throws {
        let handler = try start()
        defer { handler.stop() }
        connectUSB()
        route.state.withLock { $0.isUnreadable = true }

        setInput(Self.usb)
        settle()
        XCTAssertEqual(opened, [Device.builtIn])

        route.state.withLock { $0.isUnreadable = false }
        XCTAssertTrue(wait { isOn(Self.usb, handler) })
    }

    /// It is the default before it can be opened, and nothing says when it can.
    func testAMicrophoneThatIsNotReadyYetIsTakenLater() throws {
        let handler = try start()
        defer { handler.stop() }
        connectUSB()
        device.switchOff(Self.usb)

        setInput(Self.usb)
        settle()
        XCTAssertEqual(opened, [Device.builtIn])

        device.reconnect(Self.usb, as: "uid-\(Self.usb)")
        XCTAssertTrue(wait { isOn(Self.usb, handler) })
    }

    /// A change of the devices is no reason to try a microphone that refused.
    func testARefusedMicrophoneIsNotTriedAtEveryChange() throws {
        device.setDefaultInput(Device.headset)
        route.state.withLock { $0.input = Device.headset; $0.headsetPlays = true }
        device.refuseToOpen(Device.builtIn)
        let handler = try start()
        defer { handler.stop() }

        for _ in 0 ..< 2 {
            route.state.withLock { $0.onDevices }?()
            settle()
        }

        XCTAssertEqual(opened, [Device.builtIn, Device.headset])
        XCTAssertTrue(isOn(Device.headset, handler))
    }

    /// The configured and the rule's microphone refuse: the headset is left.
    func testTheFirstStartGetsToTheDefaultWhenBothOthersRefuse() throws {
        connectUSB()
        device.setDefaultInput(Device.headset)
        route.state.withLock { $0.input = Device.headset; $0.headsetPlays = true }
        device.refuseToOpen(Self.usb)
        device.refuseToOpen(Device.builtIn)

        let handler = try start("uid-\(Self.usb)")
        defer { handler.stop() }

        XCTAssertTrue(isOn(Device.headset, handler))
        XCTAssertEqual(opened, [Self.usb, Device.builtIn, Device.headset])
    }

    /// The same at a restart, which must end too.
    func testARestartGetsToTheDefaultWhenBothOthersRefuse() throws {
        connectUSB()
        let handler = try start("uid-\(Self.usb)")
        defer { handler.stop() }
        device.setDefaultInput(Device.headset)
        route.state.withLock { $0.input = Device.headset; $0.headsetPlays = true }
        device.refuseToOpen(Self.usb)
        device.refuseToOpen(Device.builtIn)

        device.raise(.stoppedAbnormally, on: Self.usb)

        XCTAssertTrue(wait(15) { isOn(Device.headset, handler) })
        settle()
        XCTAssertEqual(opened.suffix(2), [Device.builtIn, Device.headset])
    }

    /// Switched off, its UID resolves for a while longer.
    func testADeadConfiguredMicrophoneIsReplacedByTheRules() throws {
        connectUSB()
        device.setDefaultInput(Device.headset)
        route.state.withLock { $0.input = Device.headset; $0.headsetPlays = true }
        let handler = try start("uid-\(Self.usb)")
        defer { handler.stop() }

        device.switchOff(Self.usb)
        device.raise(.configuration, on: Self.usb)

        XCTAssertTrue(wait { isOn(Device.builtIn, handler) })
        XCTAssertFalse(opened.contains(Device.headset))
    }

    /// The configured one is there but refused, so the rule goes on deciding.
    func testTheRuleAppliesWhileTheConfiguredMicrophoneRefuses() throws {
        connectUSB()
        device.refuseToOpen(Self.usb)
        device.setDefaultInput(Device.headset)
        route.state.withLock { $0.input = Device.headset }
        let handler = try start("uid-\(Self.usb)")
        defer { handler.stop() }
        XCTAssertTrue(isOn(Device.headset, handler))

        setHeadsetPlays(true)

        XCTAssertTrue(wait { isOn(Device.builtIn, handler) })
        XCTAssertEqual(opened, [Self.usb, Device.headset, Device.builtIn], "the refused one is not tried again")
    }

    /// The sound moves off the headset, which stays the default input.
    func testTheSoundLeavingTheHeadsetDoesNotOpenItsMicrophone() throws {
        device.setDefaultInput(Device.headset)
        route.state.withLock { $0.input = Device.headset; $0.headsetPlays = true }
        let handler = try start()
        defer { handler.stop() }

        setHeadsetPlays(false)
        settle()

        XCTAssertEqual(opened, [Device.builtIn])
    }

    /// Another process takes the configured microphone, which was in use.
    func testTheMicrophoneInUseThatRefusesIsReplacedByAnotherNotTheHeadset() throws {
        connectUSB()
        device.setDefaultInput(Device.headset)
        route.state.withLock { $0.input = Device.headset; $0.headsetPlays = true }
        let handler = try start("uid-\(Self.usb)")
        defer { handler.stop() }
        device.refuseToOpen(Self.usb)

        device.raise(.stoppedAbnormally, on: Self.usb)

        XCTAssertTrue(wait(15) { isOn(Device.builtIn, handler) })
        XCTAssertFalse(opened.contains(Device.headset))
    }

    /// Unplugged, but listed for a moment longer.
    func testAMicrophoneBeingUnpluggedIsNotReplacedByTheHeadset() throws {
        connectUSB()
        device.setDefaultInput(Self.usb)
        route.state.withLock { $0.input = Self.usb }
        let handler = try start()
        defer { handler.stop() }
        XCTAssertTrue(isOn(Self.usb, handler))

        route.state.withLock { $0.input = Device.headset; $0.headsetPlays = true }
        device.setDefaultInput(Device.headset)
        device.disconnect(Self.usb)

        XCTAssertTrue(wait { isOn(Device.builtIn, handler) })
        XCTAssertFalse(opened.contains(Device.headset))
    }

    /// It failed once and then came up as the system default.
    func testAMicrophoneThatCameUpAfterAllIsNotLeftForTheHeadset() throws {
        route.state.withLock { $0.hasBuiltIn = true }
        device.refuseToOpen(Device.builtIn)
        let device = device
        let tries = TestCounter()
        device.whileStarting {
            tries.increment()
            if tries.total == 1 { device.openAgain(Device.builtIn) }
        }
        let handler = try start()
        defer { handler.stop() }
        XCTAssertEqual(opened, [Device.builtIn, Device.builtIn])

        setHeadsetPlays(true)
        setInput(Device.headset)
        settle()

        XCTAssertEqual(opened, [Device.builtIn, Device.builtIn])
    }

    /// Unplugged and plugged in again, a microphone that refused gets another try.
    func testARefusedMicrophoneIsTriedAgainAfterItWasGone() throws {
        device.setDefaultInput(Device.headset)
        route.state.withLock { $0.input = Device.headset; $0.headsetPlays = true }
        device.refuseToOpen(Device.builtIn)
        let handler = try start()
        defer { handler.stop() }
        XCTAssertTrue(isOn(Device.headset, handler))

        device.disconnect(Device.builtIn)
        route.state.withLock { state in
            state.hasBuiltIn = false
            return state.onDevices
        }?()
        settle()
        device.openAgain(Device.builtIn)
        device.reconnect(Device.builtIn, as: "uid-\(Device.builtIn)")
        route.state.withLock { state in
            state.hasBuiltIn = true
            return state.onDevices
        }?()

        XCTAssertTrue(wait { isOn(Device.builtIn, handler) })
    }

    /// The rule's microphone stalled. A change of the devices alone does not
    /// revive it, its return after it was gone does.
    func testAStalledMicrophoneIsRevivedWhenItIsBack() throws {
        let harness = MicWatchdogHarness()
        defer { harness.tearDown() }
        let handler = try harness.makeHandler()
        let ready = OSAllocatedUnfairLock(initialState: true)
        handler.automaticInput.isReady = { _ in ready.withLock { $0 } }
        handler.automaticInputDeviceUID = { _, _ in "mic" }
        handler.automaticInput.noteInUse("mic")
        harness.clock.advance(by: 120) { settle(handler) }
        XCTAssertEqual(harness.stalls.count, 1)
        let stalled = harness.sessions.count

        func change() {
            handler.noteAutomaticInputChange()
            harness.clock.advance(by: MicAutomaticInput.settleTime + 0.1)
            handler.automaticInput.queue.sync {}
            settle(handler)
            settle(handler)
        }
        change()
        XCTAssertEqual(harness.sessions.count, stalled, "nothing about the microphone changed")

        ready.withLock { $0 = false }
        change()
        ready.withLock { $0 = true }
        change()

        XCTAssertEqual(harness.sessions.count, stalled + 1)
        XCTAssertTrue(handler.isRecording)
    }

    /// The microphone stalled and a headset connects: it is the way out.
    func testAHeadsetRescuesACaptureWhoseMicrophoneStalled() throws {
        let harness = MicWatchdogHarness()
        defer { harness.tearDown() }
        let handler = try harness.makeHandler()
        handler.automaticInput.isReady = { _ in true }
        handler.automaticInputDeviceUID = { _, unusable in unusable.contains("mic") ? "headset" : "mic" }
        handler.automaticInput.noteInUse("mic")
        harness.clock.advance(by: 120) { settle(handler) }
        XCTAssertEqual(harness.stalls.count, 1)

        handler.handleDefaultInputDeviceChanged()
        settle(handler)

        XCTAssertTrue(handler.isRecording)
        XCTAssertEqual(harness.sessions.last?.requestedDeviceUID, "headset")
    }

    /// The user picks the microphone that refused in System Settings.
    func testARefusedMicrophoneIsTriedAgainWhenItIsMadeTheDefault() throws {
        device.setDefaultInput(Device.headset)
        route.state.withLock { $0.input = Device.headset; $0.headsetPlays = true }
        device.refuseToOpen(Device.builtIn)
        let handler = try start()
        defer { handler.stop() }
        XCTAssertTrue(isOn(Device.headset, handler))
        device.openAgain(Device.builtIn)

        setInput(Device.builtIn)

        XCTAssertTrue(wait { isOn(Device.builtIn, handler) })
    }

    func testStoppingRemovesEveryListener() throws {
        let handler = try start()
        XCTAssertTrue(route.isWatched)

        handler.stop()

        XCTAssertFalse(route.isWatched)
    }
}
