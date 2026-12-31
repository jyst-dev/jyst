// Jyst-local addition, not part of pasrom/meeting-transcriber (see THIRD-PARTY-NOTICES.md).
import CoreAudio
import Foundation
import os

private let logger = Logger(subsystem: "com.meetingtranscriber.audiotap", category: "MicCapture")

/// Which microphone to record from while none is configured, or while the
/// configured one is missing. Without a rule that is the system default input.
///
/// A Bluetooth headset that connects becomes the default input, and opening it
/// puts the headset in call mode. The app knows which microphone to take
/// instead; this asks it again whenever the answer may have changed.
final class MicAutomaticInput: @unchecked Sendable {
    // Set before the capture starts.

    /// The app's rule: the UID to record from, or nil for the system default.
    /// Called off the main queue, because it reads devices from Core Audio.
    var rule: (@Sendable () -> String?)?
    /// Whether the microphone with a UID could be opened right now.
    var isReady: @Sendable (String) -> Bool = { MicInputSession.isReady(uid: $0) }
    /// Registers a listener for the system default output, which the rule
    /// depends on too. Returns what removes it again.
    var observeDefaultOutput: @Sendable (@escaping @Sendable () -> Void) -> (@Sendable () -> Void)? = {
        DefaultInputListenerRegistrar.register($0, for: kAudioHardwarePropertyDefaultOutputDevice)
    }

    /// Seconds to wait after a change before asking the rule. A headset moves
    /// the default input and output one after the other, and between the two
    /// its microphone looks safe to open.
    static let settleTime: TimeInterval = 0.3

    fileprivate let queue = DispatchQueue(label: "com.meetingtranscriber.audiotap.mic-automatic", qos: .userInitiated)
    /// Which change is the latest one. Main queue only.
    fileprivate var change = 0
    /// Restarts made for the latest change, bounded so that a device which
    /// never comes up as asked cannot keep cutting the recording.
    fileprivate var restarts = 0
    fileprivate static let maxRestartsPerChange = 3
    private let passedOver = OSAllocatedUnfairLock(initialState: false)

    /// What to open now: the rule's microphone, or by its UID the one that is
    /// the default. An input opened as "the default" is restarted at once when
    /// that moves, before the rule can be asked. Nil without a rule, or while
    /// its microphone is passed over.
    func pick(defaultUID: () -> String?) -> String? {
        guard let rule, !passedOver.withLock({ $0 }) else { return nil }
        return rule() ?? defaultUID()
    }

    /// The rule's microphone is there but does not open, so the system default
    /// is used until the devices change.
    func passOver() {
        passedOver.withLock { $0 = true }
    }

    fileprivate func reconsider() {
        passedOver.withLock { $0 = false }
    }
}

extension MicCaptureHandler {
    /// Decides the microphone while no configured one is in use, in place of
    /// the system default input. Set before `start`; called off the main queue.
    public var automaticInputDeviceUID: (@Sendable () -> String?)? {
        get { automaticInput.rule }
        set { automaticInput.rule = newValue }
    }

    /// The rule decides, rather than a configured microphone that is there.
    var followsAutomaticInput: Bool {
        automaticInput.rule != nil && currentRestartTarget() == nil
    }

    /// The default input, the default output or the list of devices changed.
    /// Main queue.
    func noteAutomaticInputChange() {
        guard automaticInput.rule != nil else { return }
        automaticInput.reconsider()
        automaticInput.change += 1
        automaticInput.restarts = 0
        let change = automaticInput.change
        scheduleOnMain(MicAutomaticInput.settleTime) { [weak self] in
            guard let self, change == automaticInput.change else { return }
            checkAutomaticInput()
        }
    }

    /// Restarts on the rule's microphone if the recording is on another one.
    /// Also called after every adoption: a change that came while the attempt
    /// was out restarted nothing. Main queue.
    func checkAutomaticInput() {
        guard isRecording, followsAutomaticInput else { return }
        let (input, change) = (automaticInput, automaticInput.change)
        let readDefaultInputUID = inputListenerRegistrar.readDefaultInputUID
        input.queue.async { [weak self] in
            // One that is listed but not usable yet would only cost a gap.
            guard let wanted = input.pick(defaultUID: readDefaultInputUID) ?? readDefaultInputUID(),
                  input.isReady(wanted) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, change == automaticInput.change else { return }
                moveToAutomaticInput(wanted)
            }
        }
    }

    private func moveToAutomaticInput(_ wanted: String) {
        guard isRecording, followsAutomaticInput else { return }
        guard session.boundInputDevice?.uid != wanted else {
            logger.info("Mic: already on the microphone to use, keeping it")
            return
        }
        guard automaticInput.restarts < MicAutomaticInput.maxRestartsPerChange else {
            logger.error("Mic: the microphone to use did not come up, keeping the one in use")
            return
        }
        logger.info("Mic: the microphone to use changed")
        if handleDeviceChange() { automaticInput.restarts += 1 }
    }
}
