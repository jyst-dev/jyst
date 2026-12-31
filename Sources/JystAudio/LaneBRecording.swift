// Lane B (system audio) recording seam.
//
// The coordinator depends on this protocol, not on `SystemAudioRecorder`'s
// concrete type. Production binds this to `SystemAudioRecorder` via
// `RecordingCoordinator`'s default `laneBFactory`; tests inject a
// `CannedPCMLaneBRecorder` (in `Tests/`) that pumps a fixture through
// the same `liveSink` contract without a Core Audio Tap.
//
// The SAR-denied path is observable via `start()` throwing
// `SystemAudioRecorder.Error.systemAudioRecordingDenied` — fakes can
// throw the same concrete error to exercise the coordinator's
// `.systemAudioRecordingDenied` state transition. The concrete type
// reference is intentional: that specific error drives UI copy
// (SPEC §10.10), not a generic failure.

import AudioTapLib
import Foundation

public protocol LaneBRecording: AnyObject, Sendable {
    var outputURL: URL { get }

    /// Fires when the vendored capture's restart budget is exhausted.
    /// Set before `start()`; see `SystemAudioRecorder.onGiveUp`.
    var onGiveUp: (@Sendable () -> Void)? { get set }

    /// Fires when the silent-track watchdog gives up. Disabled by
    /// default in production (see `SystemAudioRecorder`); tests may
    /// invoke it to exercise coordinator responses.
    var onSilentTrackWatchdogGaveUp: (@Sendable () -> Void)? { get set }

    /// SPEC §6.4 observer. Called from the live sink with mono Float32
    /// samples at 16 kHz. Must be non-blocking. Set before `start()`.
    var liveSink: LiveAudioSink? { get set }

    /// Host time the recording began at, so this lane begins there too and
    /// stays in step with Lane A (SPEC §6.1). Without it the lane begins at the
    /// call app's first sound. Set before `start()`.
    var recordingStart: UInt64? { get set }

    /// Throws `SystemAudioRecorder.Error.systemAudioRecordingDenied` on
    /// a denied TCC grant. Tests reproduce the SAR-denied path by
    /// throwing the same case from the fake's `start()`.
    func start() throws

    /// Idempotent; mirrors `SystemAudioRecorder.stop()`.
    func stop()
}
