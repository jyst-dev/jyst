// Lane A (microphone) recording seam.
//
// The coordinator (and anything else that orchestrates a Jyst session)
// depends on this protocol, not on `MicRecorder`'s concrete type. The
// production path binds the protocol to `MicRecorder` via the default
// `laneAFactory` in `RecordingCoordinator.init`; tests inject a
// `CannedPCMLaneARecorder` (in `Tests/`) that pumps a fixture file into
// the same `onInputBuffer` contract without touching CoreAudio.
//
// Surface is deliberately minimal — just what `RecordingCoordinator`
// touches today:
//   - `onInputBuffer` for the SPEC §6.4 signal-monitor wiring,
//   - `start` / `stop` for session lifecycle.
// Static format constants (sampleRate, channels, bitDepth) stay on the
// concrete type because the sidecar-metadata writer depends on
// `MicRecorder` directly for those values.

import Foundation

public protocol LaneARecording: AnyObject, Sendable {
    /// SPEC §6.4 observer. Called from the live-sink (production: the
    /// vendored `MicCaptureHandler`; tests: `CannedPCMLaneARecorder`)
    /// with mono Float32 samples at 16 kHz. Must be non-blocking.
    /// Set before `start()`.
    var onInputBuffer: (@Sendable (UnsafeBufferPointer<Float>) -> Void)? { get set }

    func start() throws

    @discardableResult
    func stop() throws -> (bytesWritten: Int, finalURL: URL)
}
