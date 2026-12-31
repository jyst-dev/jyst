// Jyst-local addition, not part of pasrom/meeting-transcriber (see THIRD-PARTY-NOTICES.md).
import CoreAudio
import Foundation
import os

private let logger = Logger(subsystem: "com.meetingtranscriber.audiotap", category: "MicCapture")

/// Which microphone to record from while no configured one is in use. Without
/// a rule that is the system default input.
///
/// A Bluetooth headset that connects becomes the default input, and opening it
/// puts the headset in call mode. The app knows which microphone to take
/// instead; this asks it again whenever the answer may have changed.
final class MicAutomaticInput: @unchecked Sendable {
    // Set before the capture starts.

    /// The app's rule. Given the UID recorded from so far, if any, it answers
    /// the UID to record from, or nil when the devices cannot be read. Called
    /// off the main queue, because it reads them from Core Audio.
    var rule: (@Sendable (_ current: String?) -> String?)?
    /// Whether the microphone with a UID could be opened right now.
    var isReady: @Sendable (String) -> Bool = { MicInputSession.isReady(uid: $0) }
    /// Registers a listener for the system default output, which the rule
    /// depends on too. Returns what removes it again.
    var observeDefaultOutput: @Sendable (@escaping @Sendable () -> Void) -> (@Sendable () -> Void)? = {
        DefaultInputListenerRegistrar.register($0, for: kAudioHardwarePropertyDefaultOutputDevice)
    }
    /// Seconds between two looks at a microphone that is not ready yet.
    var lookInterval: TimeInterval = 2

    /// Seconds to wait after a change before asking the rule, so the changes
    /// one device makes are answered once.
    static let settleTime: TimeInterval = 0.3
    fileprivate static let maxLooks = 30
    fileprivate static let maxRestartsPerChange = 3

    fileprivate let queue = DispatchQueue(label: "com.meetingtranscriber.audiotap.mic-automatic", qos: .userInitiated)

    // Main queue only.

    /// Which change is the latest one.
    fileprivate var change = 0
    /// Restarts made for the latest change, bounded so that a device which
    /// never comes up as asked cannot keep cutting the recording.
    fileprivate var restarts = 0
    fileprivate var looks = 0

    private struct Shared {
        /// The microphone recorded from last.
        var current: String?
        /// The rule's microphone the latest attempt opens, nil if it opens another.
        var attempted: String?
        /// The rule's microphones that were there and did not open. Each try
        /// cuts a gap, so one is tried again only after it was gone.
        var refused: Set<String> = []
    }

    private let shared = OSAllocatedUnfairLock(initialState: Shared())

    fileprivate func noteInUse(_ uid: String?) {
        guard let uid else { return }
        shared.withLock { $0.current = uid }
    }

    fileprivate func noteAttempt(_ uid: String?) {
        shared.withLock { $0.attempted = uid }
    }

    /// The microphone of the latest attempt did not open. False if that was
    /// not the rule's.
    func noteRefused() -> Bool {
        shared.withLock { state in
            guard let attempted = state.attempted else { return false }
            state.refused.insert(attempted)
            return true
        }
    }

    /// What to open now, nil for the system default input: when the rule's
    /// microphone refused before, or does not get ready.
    fileprivate func pick() -> String? {
        let current = shared.withLock { $0.current }
        guard let uid = rule?(current) ?? current else { return nil }
        guard waitUntilReady(uid) else { return nil }
        return shared.withLock { $0.refused.contains(uid) } ? nil : uid
    }

    /// What the running recording should be on, nil when that is not known or
    /// not ready yet, and there is reason to look again.
    fileprivate func look(defaultUID: () -> String?) -> String? {
        guard let uid = rule?(shared.withLock { $0.current }) else { return nil }
        guard isReady(uid) else {
            _ = shared.withLock { $0.refused.remove(uid) }
            return nil
        }
        guard shared.withLock({ $0.refused.contains(uid) }) else { return uid }
        return defaultUID().flatMap { isReady($0) ? $0 : nil }
    }

    /// About a second, as `MicInputSession` gives a device in the middle of a
    /// change.
    fileprivate func waitUntilReady(_ uid: String) -> Bool {
        for _ in 0 ..< 10 {
            if isReady(uid) { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return isReady(uid)
    }
}

extension MicCaptureHandler {
    /// Decides the microphone while no configured one is in use, in place of
    /// the system default input: given the UID recorded from so far, answers
    /// the UID to record from, or nil when it cannot tell. Set before `start`;
    /// called off the main queue.
    public var automaticInputDeviceUID: (@Sendable (_ current: String?) -> String?)? {
        get { automaticInput.rule }
        set { automaticInput.rule = newValue }
    }

    /// The UID an attempt for `deviceUID` opens, nil for the system default.
    /// Restart queue. With a rule, a configured microphone that is not usable
    /// is left out here: the session would take the system default by itself.
    func inputToOpen(for deviceUID: String?, generation: Int) -> String? {
        guard automaticInput.rule != nil else { return deviceUID }
        automaticInput.noteAttempt(nil)
        if let deviceUID {
            let isListed = startSeams.resolveDeviceID(deviceUID) != kAudioObjectUnknown
            if isListed, automaticInput.waitUntilReady(deviceUID) { return deviceUID }
            if arbiter.withLock({ $0.phase == .attemptInFlight(generation: generation) }) {
                recordPinFailure(isListed ? .refused : .absent)
            }
        }
        let uid = automaticInput.pick()
        automaticInput.noteAttempt(uid)
        return uid
    }

    /// The rule decides, rather than a configured microphone that is in use.
    private var followsAutomaticInput: Bool {
        guard automaticInput.rule != nil else { return false }
        return selectedDeviceUID == nil || session.boundInputDevice?.uid != selectedDeviceUID
    }

    /// The default input, the default output or the list of devices changed.
    /// Returns whether the rule answers it. Main queue.
    @discardableResult
    func noteAutomaticInputChange() -> Bool {
        guard isRecording, followsAutomaticInput else { return false }
        automaticInput.change += 1
        automaticInput.restarts = 0
        automaticInput.looks = 0
        checkAutomaticInput(after: MicAutomaticInput.settleTime)
        return true
    }

    /// After every adoption, the first one included: a change that came while
    /// the attempt was out restarted nothing. Main queue.
    func noteAutomaticInputAdopted() {
        guard automaticInput.rule != nil else { return }
        automaticInput.noteInUse(session.boundInputDevice?.uid)
        checkAutomaticInput()
    }

    private func checkAutomaticInput(after delay: TimeInterval) {
        let change = automaticInput.change
        scheduleOnMain(delay) { [weak self] in
            guard let self, change == automaticInput.change else { return }
            checkAutomaticInput()
        }
    }

    /// Restarts on the rule's microphone if the recording is on another one.
    private func checkAutomaticInput() {
        guard isRecording, followsAutomaticInput else { return }
        let (input, change) = (automaticInput, automaticInput.change)
        let readDefaultInputUID = inputListenerRegistrar.readDefaultInputUID
        input.queue.async { [weak self] in
            let wanted = input.look(defaultUID: readDefaultInputUID)
            DispatchQueue.main.async { [weak self] in
                guard let self, change == automaticInput.change else { return }
                if let wanted {
                    moveToAutomaticInput(wanted)
                } else if automaticInput.looks < MicAutomaticInput.maxLooks {
                    automaticInput.looks += 1
                    checkAutomaticInput(after: automaticInput.lookInterval)
                }
            }
        }
    }

    private func moveToAutomaticInput(_ wanted: String) {
        guard isRecording, followsAutomaticInput, session.boundInputDevice?.uid != wanted else { return }
        guard automaticInput.restarts < MicAutomaticInput.maxRestartsPerChange else {
            logger.error("Mic: the microphone to use did not come up, keeping the one in use")
            return
        }
        guard case let .launchAttempt(generation) = arbiter.withLock({ $0.handle(.deviceChanged) }) else { return }
        automaticInput.restarts += 1
        logger.info("Mic: the microphone to use changed")
        recordRestart(stalled: false, fromConfigurationChange: false)
        // Not the configured microphone: `+DeviceReturn` goes back to that one.
        launchRestartAttempt(deviceUID: nil, generation: generation)
    }
}
