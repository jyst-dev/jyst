// Test-only Lane A recorder that reads a committed PCM fixture and
// feeds it to `onInputBuffer` while writing Int16 LE to disk — the
// same format and shape `MicRecorder` produces in production.
//
// Scenario tests build this via the coordinator's `laneAFactory` DI
// seam and retain a reference, awaiting `pumpFinished` before calling
// Stop. Pump runs on a detached Task — not wall-clock rate, just
// back-to-back chunks — so `swift test` stays fast. Scenarios that
// need wall-clock timing (lane-health debounce) are out of scope for
// this harness and belong with the ChannelSignalMonitor unit tests,
// which already exercise them.

import Foundation

@testable import JystAudio

final class CannedPCMLaneARecorder: LaneARecording, @unchecked Sendable {
    let outputURL: URL
    let preferredInputDeviceUID: String?
    var onInputBuffer: (@Sendable (UnsafeBufferPointer<Float>) -> Void)?

    /// Fires once the fake has pumped every sample through
    /// `onInputBuffer` and written it to `outputURL`.
    /// Scenario tests await this before invoking the coordinator's
    /// stop flow, so byte-count / sample-count assertions are
    /// deterministic.
    private(set) var pumpFinished: CannedRecorderCompletionSignal

    private let fixture: URL
    private let framesPerChunk: Int
    private let lock = NSLock()
    private var handle: FileHandle?
    private var pumpTask: Task<Void, Never>?
    private var bytesWritten: Int = 0
    private var started: Bool = false

    init(
        fixture: URL,
        outputURL: URL,
        preferredInputDeviceUID: String? = nil,
        framesPerChunk: Int = 1600
    ) {
        self.fixture = fixture
        self.outputURL = outputURL
        self.preferredInputDeviceUID = preferredInputDeviceUID
        self.framesPerChunk = framesPerChunk
        self.pumpFinished = CannedRecorderCompletionSignal()
    }

    func start() throws {
        try lock.withLock {
            guard !started else { return }
            started = true
            let fm = FileManager.default
            guard
                fm.createFile(
                    atPath: outputURL.path, contents: nil,
                    attributes: [.posixPermissions: 0o600])
            else {
                throw CannedRecorderError.outputFileNotCreatable
            }
            handle = try FileHandle(forWritingTo: outputURL)
            let pcm = try Data(contentsOf: fixture)
            pumpTask = Task.detached(priority: .userInitiated) { [weak self] in
                self?.pump(pcm: pcm)
            }
        }
    }

    @discardableResult
    func stop() throws -> (bytesWritten: Int, finalURL: URL) {
        pumpTask?.cancel()
        return try lock.withLock { () throws -> (bytesWritten: Int, finalURL: URL) in
            let snapshot = (bytesWritten, outputURL)
            try handle?.synchronize()
            try handle?.close()
            handle = nil
            return snapshot
        }
    }

    private func pump(pcm: Data) {
        let totalSamples = pcm.count / MemoryLayout<Int16>.size
        var frameIndex = 0
        pcm.withUnsafeBytes { raw in
            let int16Base = raw.bindMemory(to: Int16.self)
            while frameIndex < totalSamples, !Task.isCancelled {
                let remaining = totalSamples - frameIndex
                let chunk = min(framesPerChunk, remaining)
                // Convert Int16 → Float32 [-1, 1] for the observer.
                var floats = [Float](repeating: 0, count: chunk)
                for i in 0..<chunk {
                    floats[i] = Float(int16Base[frameIndex + i]) / 32767.0
                }
                let observer = lock.withLock { onInputBuffer }
                floats.withUnsafeBufferPointer { buf in
                    observer?(buf)
                }
                // Write the original Int16 bytes straight through —
                // same shape MicRecorder emits.
                let byteOffset = frameIndex * MemoryLayout<Int16>.size
                let byteCount = chunk * MemoryLayout<Int16>.size
                let slice = Data(
                    bytes: raw.baseAddress!.advanced(by: byteOffset),
                    count: byteCount
                )
                lock.withLock {
                    guard let handle else { return }
                    do {
                        try handle.write(contentsOf: slice)
                        bytesWritten += byteCount
                    } catch {
                        // Test fake: swallow — the test's byte-count
                        // assertion will fail loudly if this happens.
                    }
                }
                frameIndex += chunk
            }
        }
        pumpFinished.signal()
    }
}

enum CannedRecorderError: Error {
    case outputFileNotCreatable
}

/// One-shot signal used by scenario tests to await a background pump.
/// Safe to signal before a waiter is registered (signal is latched),
/// and a second signal is a no-op. A second waiter before signal
/// traps via `preconditionFailure` — the scenario harness only has
/// one awaiter per pump today, and queuing many waiters is out of
/// scope; the explicit trap keeps the failure mode legible instead
/// of silently leaking a continuation.
final class CannedRecorderCompletionSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var signaled: Bool = false

    func wait() async {
        let shouldSuspend: Bool = lock.withLock {
            if signaled { return false }
            return true
        }
        guard shouldSuspend else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let resumeNow: Bool = lock.withLock {
                if signaled { return true }
                if continuation != nil {
                    preconditionFailure(
                        "CannedRecorderCompletionSignal.wait() called twice "
                            + "concurrently; this signal supports a single waiter."
                    )
                }
                continuation = cont
                return false
            }
            if resumeNow { cont.resume() }
        }
    }

    func signal() {
        let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
            if signaled { return nil }
            signaled = true
            let waiter = continuation
            continuation = nil
            return waiter
        }
        waiter?.resume()
    }
}
