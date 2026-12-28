import AVFoundation
import AudioTapLib
import Foundation
import os.log

private let micLogger = Logger(
    subsystem: "dev.jyst.Jyst",
    category: "MicRecorder"
)

/// Lane A microphone recorder. Streams mic input through the vendored
/// `MicCaptureHandler` (same package that Lane B uses for CATap), receives
/// the already-resampled 16 kHz mono Float32 samples via its live sink,
/// converts to Int16 LE, and writes raw PCM to disk as they arrive — the
/// session is never held in RAM.
///
/// SPEC §6.5 AirPods guard: optionally pins a specific input device by
/// UID. The vendored handler drives the input via a plain IO proc, not
/// `AVAudioEngine`, which is the only reliable way to keep an unwanted
/// BT headset off the input — `AVAudioEngine`'s input graph ignores a
/// post-init device switch (observed in Phase 2c smoke; see Issue #31).
///
/// Threading: `start` / `stop` run on the caller's isolation and are
/// serialized by an internal lock. The vendored handler calls `liveSink`
/// synchronously on its render-adjacent queue. Observers are snapshotted
/// under the lock but invoked outside it (NSLock is non-reentrant),
/// mirroring the `SystemAudioRecorder` pattern.
public final class MicRecorder: LaneARecording, @unchecked Sendable {
    public enum State: Sendable, Equatable {
        case idle
        case recording(startedAt: Date)
        case stopped(bytesWritten: Int, finalURL: URL)
    }

    public enum Error: Swift.Error, Equatable {
        case alreadyRunning
        case notRunning
        case fileCreationFailed(path: String)
        case engineStartFailed(String)
    }

    public static let sampleRate: Int = 16_000
    public static let channels: Int = 1
    public static let bitDepth: Int = 16

    public let outputURL: URL

    public var state: State { lock.withLock { _state } }

    /// SPEC §6.4 lane diagnostics hook. Called from the vendored handler's
    /// live sink with mono Float32 samples at 16 kHz — same shape
    /// `ChannelSignalMonitor.pushLaneA` expects. Must be non-blocking:
    /// runs on the render-adjacent queue. Set before `start()`.
    public var onInputBuffer: (@Sendable (UnsafeBufferPointer<Float>) -> Void)? {
        get { lock.withLock { _onInputBuffer } }
        set { lock.withLock { _onInputBuffer = newValue } }
    }

    /// CoreAudio device UID of the microphone this recorder is pinned to.
    /// `nil` means "follow the system default input" — the vendored
    /// handler also follows device-change notifications in that mode. Set
    /// only via `init(outputURL:, preferredInputDeviceUID:)`.
    public let preferredInputDeviceUID: String?

    public init(outputURL: URL, preferredInputDeviceUID: String? = nil) {
        self.outputURL = outputURL
        self.preferredInputDeviceUID = preferredInputDeviceUID
    }

    public func start() throws {
        // Phase 1 — reserve, under the lock. `_startInFlight` prevents a
        // concurrent start() while the handler brings its first engine up
        // without holding the lock across the slow call.
        try lock.withLock {
            guard case .idle = _state, !_startInFlight else { throw Error.alreadyRunning }
            _startInFlight = true
        }

        do {
            try bringUp()
        } catch {
            lock.withLock { _startInFlight = false }
            throw error
        }
    }

    @discardableResult
    public func stop() throws -> (bytesWritten: Int, finalURL: URL) {
        try _stop()
    }

    // MARK: - Internal state (lock-protected)

    private let lock = NSLock()
    private var _state: State = .idle
    private var _startInFlight: Bool = false
    private var _bytesWritten: Int = 0
    private var _onInputBuffer: (@Sendable (UnsafeBufferPointer<Float>) -> Void)?
    private var _rateMismatchLogged: Bool = false
    private var handle: FileHandle?
    private var handler: MicCaptureHandler?

    /// Phase 2 of `start()`. Runs *outside* the lock so slow CoreAudio
    /// bringup (the vendored handler's `start()` can wait up to ~5 s for
    /// the first engine on BT reconnect) doesn't serialize `state` reads
    /// on the main thread.
    private func bringUp() throws {
        let fm = FileManager.default
        guard
            fm.createFile(
                atPath: outputURL.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            )
        else {
            throw Error.fileCreationFailed(path: outputURL.path)
        }
        let newHandle = try FileHandle(forWritingTo: outputURL)

        // Live-only mode: outputURL nil so the handler writes no WAV
        // (we write raw PCM from liveSink); boostsQuietBuiltInMic left
        // at `true` so built-in-mic levels match pre-vendored behavior.
        let newHandler = MicCaptureHandler(
            outputURL: nil,
            liveSink: makeLiveSink()
        )

        do {
            try newHandler.start(deviceUID: preferredInputDeviceUID)
        } catch {
            try? newHandle.close()
            try? fm.removeItem(at: outputURL)
            throw Error.engineStartFailed(error.localizedDescription)
        }

        // Phase 3 — publish, under the lock. A buffer that arrives
        // between `handler.start()` returning and this withLock block
        // calling `handle.write` reads `_state == .idle` in `consume()`
        // and short-circuits, dropping a few opening samples. That's
        // the same corner the old AVAudioEngine path had; the vendored
        // handler is instrumented to tolerate a dropped leading tap
        // (`MicDeliveryMonitor`).
        lock.withLock {
            handle = newHandle
            handler = newHandler
            _bytesWritten = 0
            _rateMismatchLogged = false
            _state = .recording(startedAt: Date())
            _startInFlight = false
        }
    }

    private func _stop() throws -> (bytesWritten: Int, finalURL: URL) {
        // Phase 1 — flip state and snapshot resources under the lock.
        // The live sink sees `_state != .recording` on the next buffer
        // and short-circuits, so buffers in flight don't race the close.
        let (handlerToStop, handleToClose, finalBytes): (MicCaptureHandler?, FileHandle?, Int) =
            try lock.withLock {
                guard case .recording = _state else { throw Error.notRunning }
                let snapshot = (handler, handle, _bytesWritten)
                _state = .stopped(bytesWritten: _bytesWritten, finalURL: outputURL)
                return snapshot
            }

        // Phase 2 — outside the lock: handler.stop() drains its queues
        // and may re-enter the live sink briefly, which takes the lock
        // to read _state and exits cleanly.
        handlerToStop?.stop()
        try handleToClose?.synchronize()
        try handleToClose?.close()

        // Phase 3 — clear references.
        lock.withLock {
            handle = nil
            handler = nil
        }

        return (bytesWritten: finalBytes, finalURL: outputURL)
    }

    /// Returns a `LiveAudioSink` closure that writes the vendored handler's
    /// buffers into our raw-PCM file and feeds the §6.4 observer. Captures
    /// `self` weakly so a late buffer (post-stop) doesn't pin the recorder.
    private func makeLiveSink() -> LiveAudioSink {
        return { [weak self] buffer in
            self?.consume(buffer: buffer)
        }
    }

    private func consume(buffer: LiveAudioBuffer) {
        // §6.4 observer first — same snapshot-outside-lock pattern
        // handleBuffer used pre-vendored, so ChannelSignalMonitor sees
        // every buffer whether or not we succeed in writing it.
        let observer = lock.withLock { _onInputBuffer }
        buffer.samples.withUnsafeBufferPointer { ptr in
            observer?(ptr)
        }

        lock.withLock {
            guard case .recording = _state, let handle else { return }

            // Vendored comment: samples are mono Float32 at the file
            // rate (typically 16 kHz post-resample). If a BT headset
            // falls back to its native rate mid-session, we'd be
            // writing wrong-rate samples to a 16 kHz file — short-
            // circuit and log once per session so SPEC §6.4 has a
            // record of why Lane A is short.
            guard buffer.sampleRate == Self.sampleRate else {
                if !_rateMismatchLogged {
                    _rateMismatchLogged = true
                    micLogger.error(
                        "Lane A buffer rate mismatch: got \(buffer.sampleRate, privacy: .public) Hz, expected \(Self.sampleRate, privacy: .public) Hz — dropping buffers"
                    )
                }
                return
            }

            // Float32 [-1, 1] → Int16 LE. Clamp defensively; the
            // vendored path can emit >1.0 if it hits a makeup-gain
            // peak (`boostsQuietBuiltInMic`). `sample.isFinite` keeps
            // a NaN/inf from reaching `Int16(_:)`, which traps.
            let frames = buffer.samples.count
            var int16Samples = [Int16]()
            int16Samples.reserveCapacity(frames)
            for sample in buffer.samples {
                let safe = sample.isFinite ? sample : 0.0
                let clamped = max(-1.0, min(1.0, safe))
                int16Samples.append(Int16(clamped * 32767))
            }

            let totalBytes = int16Samples.count * MemoryLayout<Int16>.size
            guard totalBytes > 0 else { return }
            int16Samples.withUnsafeBufferPointer { buf in
                let data = Data(bytes: buf.baseAddress!, count: totalBytes)
                do {
                    try handle.write(contentsOf: data)
                    _bytesWritten += totalBytes
                } catch {
                    // Session proceeds with fewer bytes; disk-full and
                    // similar show up as a short file. Richer error
                    // surfacing lives in SPEC §6.4 diagnostics — not
                    // this module.
                }
            }
        }
    }
}
