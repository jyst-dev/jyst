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

    typealias Rule = @Sendable (_ current: String?, _ unusable: Set<String>) -> String?

    /// The app's rule. Given the UID recorded from so far, if any, and those
    /// that cannot be used, it answers the UID to record from, or nil when the
    /// devices cannot be read or none is left. Called off the main queue,
    /// because it reads them from Core Audio.
    var rule: Rule?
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
    /// Kept short: an attempt that misses its deadline ends the track.
    private static let readyWaits = 5
    private static let readyWait: TimeInterval = 0.1
    fileprivate static let maxLooks = 30
    fileprivate static let maxRestartsPerChange = 3

    let queue = DispatchQueue(label: "com.meetingtranscriber.audiotap.mic-automatic", qos: .userInitiated)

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
        /// Microphones that were there and did not open, or stalled. Each try
        /// cuts a gap, so one is tried again only after it was gone, or when
        /// the user makes it the default input.
        var refused: Set<String> = []
        /// The microphone recorded from last went away since the capture stalled.
        var wentAway = false
    }

    private let shared = OSAllocatedUnfairLock(initialState: Shared())

    func noteInUse(_ uid: String?) {
        shared.withLock { state in
            state.wentAway = false
            guard let uid else { return }
            state.current = uid
            state.refused.remove(uid)
        }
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

    /// What to open now, nil for the system default input when nothing the
    /// rule names can be used. A microphone that is not ready gets half a
    /// second, all of them together; the rule is asked again meanwhile, since
    /// one that is being unplugged is still listed for a moment.
    fileprivate func pick(excluding configured: String?) -> String? {
        guard let rule else { return nil }
        let state = shared.withLock { $0 }
        var unusable = state.refused
        if let configured { unusable.insert(configured) }
        var waitsLeft = Self.readyWaits
        while true {
            let uid = rule(state.current, unusable)
            if let uid, isReady(uid) { return uid }
            if waitsLeft > 0 {
                waitsLeft -= 1
                Thread.sleep(forTimeInterval: Self.readyWait)
            } else if let uid, unusable.insert(uid).inserted {
                continue
            } else {
                break
            }
        }
        // The devices could not be read: go on with the one there was.
        guard let current = state.current, !unusable.contains(current), isReady(current) else { return nil }
        return current
    }

    /// What the running recording should be on, nil when that is not known or
    /// not ready yet, and there is reason to look again.
    fileprivate func look(excluding configured: String?) -> String? {
        let refused = shared.withLock { $0.refused }
        let gone = refused.filter { !isReady($0) }
        let state = shared.withLock { state in
            state.refused.subtract(gone)
            return state
        }
        if let current = state.current, !isReady(current) { shared.withLock { $0.wentAway = true } }
        var unusable = state.refused
        if let configured { unusable.insert(configured) }
        guard let uid = rule?(state.current, unusable), isReady(uid) else { return nil }
        return uid
    }

    /// A stalled capture is brought back. The microphone it stalled on counts
    /// as one that refused, unless it was gone since.
    func noteRevival() {
        shared.withLock { state in
            guard !state.wentAway, let current = state.current else { return }
            state.refused.insert(current)
        }
    }

    /// The user made it the default input, or a device that connected did.
    fileprivate func noteDefault(_ uid: String?) {
        guard let uid else { return }
        _ = shared.withLock { $0.refused.remove(uid) }
    }

    /// Whether `uid` may bring back a capture that stalled: another microphone
    /// than the one it stalled on, or that one after it was gone.
    fileprivate func mayRevive(on uid: String) -> Bool {
        shared.withLock { $0.wentAway || $0.current != uid }
    }

    /// Half a second for a device in the middle of a change.
    fileprivate func waitUntilReady(_ uid: String) -> Bool {
        for _ in 0 ..< Self.readyWaits {
            if isReady(uid) { return true }
            Thread.sleep(forTimeInterval: Self.readyWait)
        }
        return isReady(uid)
    }
}

extension MicCaptureHandler {
    /// Decides the microphone while no configured one is in use, in place of
    /// the system default input: given the UID recorded from so far and those
    /// that cannot be used, answers the UID to record from, or nil when it
    /// cannot tell. Set before `start`; called off the main queue.
    public var automaticInputDeviceUID: (@Sendable (_ current: String?, _ unusable: Set<String>) -> String?)? {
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
        // Asked for another one, so not the configured one again.
        let uid = automaticInput.pick(excluding: selectedDeviceUID)
        automaticInput.noteAttempt(uid)
        return uid
    }

    /// The rule decides, rather than a configured microphone that is in use.
    private var followsAutomaticInput: Bool {
        guard automaticInput.rule != nil else { return false }
        // A stalled capture that has a configured microphone waits for that
        // one (`+DeviceReturn`).
        guard isRecording else { return selectedDeviceUID == nil && isStalledForAutomaticInput }
        return selectedDeviceUID == nil || session.boundInputDevice?.uid != selectedDeviceUID
    }

    private var isStalledForAutomaticInput: Bool {
        arbiter.withLock { $0.phase == .stalled }
    }

    /// The default input, the default output or the list of devices changed.
    /// Returns whether the rule alone answers it for a running recording.
    /// Main queue.
    @discardableResult
    func noteAutomaticInputChange(ofDefaultInput: Bool = false) -> Bool {
        guard followsAutomaticInput else { return false }
        if ofDefaultInput {
            let (input, readUID) = (automaticInput, inputListenerRegistrar.readDefaultInputUID)
            // Ahead of the check below, on the same queue.
            input.queue.async { input.noteDefault(readUID()) }
        }
        automaticInput.change += 1
        automaticInput.restarts = 0
        automaticInput.looks = 0
        checkAutomaticInput(after: MicAutomaticInput.settleTime)
        return isRecording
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
        guard followsAutomaticInput else { return }
        let (input, change, configured) = (automaticInput, automaticInput.change, selectedDeviceUID)
        input.queue.async { [weak self] in
            let wanted = input.look(excluding: configured)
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
        guard followsAutomaticInput else { return }
        guard isRecording else {
            if automaticInput.mayRevive(on: wanted) { handleDeviceChange() }
            return
        }
        guard session.boundInputDevice?.uid != wanted else { return }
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
