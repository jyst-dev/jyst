import AVFoundation
import Foundation

/// Lane A microphone recorder. Streams the system default input through
/// `AVAudioEngine`, converts to 16 kHz mono Int16 LE PCM via
/// `AVAudioConverter`, and writes the raw samples to disk as they
/// arrive — the session is never held in RAM.
///
/// Threading: `start` / `stop` run on the caller's isolation and are
/// serialized by an internal lock. The AVAudioEngine input-tap callback
/// runs on an audio-render-adjacent serial queue; the same lock
/// guards the shared state so the handler and the lifecycle calls
/// never race. Lock-held sections never call `engine.stop()`, so
/// the handler cannot block a shutdown.
///
/// Known gap (SPEC §6.5 AirPods guard): this recorder uses the
/// system default input. When Bluetooth headphones are the active
/// output, SPEC asks us to force the built-in microphone. That path
/// needs real-hardware testing and ships in a dedicated follow-up PR.
public final class MicRecorder: @unchecked Sendable {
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
        case converterUnavailable
        case deviceUnavailable
    }

    public static let sampleRate: Int = 16_000
    public static let channels: Int = 1
    public static let bitDepth: Int = 16

    public let outputURL: URL

    public var state: State { lock.withLock { _state } }

    /// SPEC §6.4 lane diagnostics hook. Called from the input-tap
    /// callback with mono Float32 samples drawn from the *first* channel
    /// of the device-native input buffer, before format conversion. Must
    /// be non-blocking — runs on the audio-render-adjacent queue. Set
    /// before `start()`; threading mirrors the `onGiveUp`-style setters
    /// on `SystemAudioRecorder`.
    public var onInputBuffer: (@Sendable (UnsafeBufferPointer<Float>) -> Void)? {
        get { lock.withLock { _onInputBuffer } }
        set { lock.withLock { _onInputBuffer = newValue } }
    }

    public init(outputURL: URL) {
        self.outputURL = outputURL
    }

    public func start() throws {
        try lock.withLock { try _start() }
    }

    @discardableResult
    public func stop() throws -> (bytesWritten: Int, finalURL: URL) {
        try _stop()
    }

    // MARK: - Internal state (lock-protected)

    private let lock = NSLock()
    private var _state: State = .idle
    private var _bytesWritten: Int = 0
    private var _onInputBuffer: (@Sendable (UnsafeBufferPointer<Float>) -> Void)?
    private var handle: FileHandle?
    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?

    private func _start() throws {
        guard case .idle = _state else { throw Error.alreadyRunning }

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

        let newEngine = AVAudioEngine()
        let inputNode = newEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0 else {
            try? newHandle.close()
            try? fm.removeItem(at: outputURL)
            throw Error.deviceUnavailable
        }

        guard
            let newTargetFormat = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: Double(Self.sampleRate),
                channels: AVAudioChannelCount(Self.channels),
                interleaved: true
            ),
            let newConverter = AVAudioConverter(from: inputFormat, to: newTargetFormat)
        else {
            try? newHandle.close()
            try? fm.removeItem(at: outputURL)
            throw Error.converterUnavailable
        }

        // Publish before installing the tap: the handler reads these.
        handle = newHandle
        engine = newEngine
        converter = newConverter
        targetFormat = newTargetFormat
        _bytesWritten = 0

        inputNode.installTap(
            onBus: 0, bufferSize: 4_096, format: inputFormat
        ) { [weak self] buffer, _ in
            self?.handleBuffer(buffer)
        }

        do {
            try newEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            try? newHandle.close()
            try? fm.removeItem(at: outputURL)
            handle = nil
            engine = nil
            converter = nil
            targetFormat = nil
            throw Error.engineStartFailed(error.localizedDescription)
        }

        _state = .recording(startedAt: Date())
    }

    private func _stop() throws -> (bytesWritten: Int, finalURL: URL) {
        // Phase 1 — under the lock, flip state and snapshot the resources
        // we still need. The handler sees `_state != .recording` and
        // returns early even if a tap callback is already waiting.
        let (engineToStop, handleToClose, finalBytes): (AVAudioEngine?, FileHandle?, Int) =
            try lock.withLock {
                guard case .recording = _state else { throw Error.notRunning }
                let snapshot = (engine, handle, _bytesWritten)
                _state = .stopped(bytesWritten: _bytesWritten, finalURL: outputURL)
                return snapshot
            }

        // Phase 2 — outside the lock: engine.stop() may block waiting for
        // an in-flight tap callback, and that callback is about to take
        // the lock we would be holding.
        engineToStop?.inputNode.removeTap(onBus: 0)
        engineToStop?.stop()
        try handleToClose?.synchronize()
        try handleToClose?.close()

        // Phase 3 — clear references.
        lock.withLock {
            handle = nil
            engine = nil
            converter = nil
            targetFormat = nil
        }

        return (bytesWritten: finalBytes, finalURL: outputURL)
    }

    private func handleBuffer(_ buffer: AVAudioPCMBuffer) {
        // SPEC §6.4 diagnostics tap: snapshot the observer under the
        // lock but call it *outside* the lock. `NSLock` is not
        // reentrant, so any observer that reached back into
        // `MicRecorder` (even the `state` getter) would deadlock on
        // the audio-render-adjacent queue. Mirrors the pattern
        // `SystemAudioRecorder` uses for its `onGiveUp` family. The
        // AVAudioEngine tap owns `buffer` for the duration of this
        // callback, so pointing into its data outside the lock is
        // safe.
        let observer = lock.withLock { _onInputBuffer }
        if let observer,
            let floatData = buffer.floatChannelData,
            buffer.frameLength > 0
        {
            let samples = UnsafeBufferPointer(
                start: floatData[0], count: Int(buffer.frameLength)
            )
            observer(samples)
        }

        lock.withLock {
            guard
                case .recording = _state,
                let converter,
                let targetFormat,
                let handle
            else {
                return
            }

            let rateScale = targetFormat.sampleRate / buffer.format.sampleRate
            let outCapacity = AVAudioFrameCount(
                (Double(buffer.frameLength) * rateScale).rounded(.up) + 64
            )
            guard
                let outBuffer = AVAudioPCMBuffer(
                    pcmFormat: targetFormat, frameCapacity: outCapacity
                )
            else {
                return
            }

            var error: NSError?
            var consumed = false
            // `.noDataNow` (not `.endOfStream`) between taps: the converter
            // keeps its resampler state across `convert` calls, so lying
            // about the stream ending every ~85 ms would re-prime the
            // polyphase filter and create audible boundaries in the
            // 48 kHz → 16 kHz output. `.endOfStream` is reserved for
            // `_stop()` if we ever add an explicit drain pass.
            _ = converter.convert(to: outBuffer, error: &error) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }
            if error != nil { return }

            let frameBytes = Int(targetFormat.streamDescription.pointee.mBytesPerFrame)
            let totalBytes = Int(outBuffer.frameLength) * frameBytes
            guard totalBytes > 0, let int16Data = outBuffer.int16ChannelData else {
                return
            }
            let data = Data(bytes: int16Data[0], count: totalBytes)
            do {
                try handle.write(contentsOf: data)
                _bytesWritten += totalBytes
            } catch {
                // Session proceeds with fewer bytes; disk-full etc. shows
                // up as a short file. Richer error surfacing arrives with
                // the TCC-health / audio-diagnostics PR (SPEC §6.4).
            }
        }
    }
}
