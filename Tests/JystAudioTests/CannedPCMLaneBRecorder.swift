// Test-only Lane B recorder that reads a committed PCM fixture (Int16
// LE) and feeds it to `liveSink` while writing Float32 LE to disk —
// the same format `SystemAudioRecorder` produces.
//
// Supports a `throwOnStart` injection so scenarios can exercise the
// SAR-denied path deterministically without needing a real denied
// TCC permission.

import AudioTapLib
import Foundation

@testable import JystAudio

final class CannedPCMLaneBRecorder: LaneBRecording, @unchecked Sendable {
    let outputURL: URL
    var onGiveUp: (@Sendable () -> Void)?
    var onSilentTrackWatchdogGaveUp: (@Sendable () -> Void)?
    var liveSink: LiveAudioSink?
    var recordingStart: UInt64?

    private(set) var pumpFinished: CannedRecorderCompletionSignal

    private let fixture: URL
    private let framesPerChunk: Int
    private let throwOnStart: (any Error)?
    private let lock = NSLock()
    private var handle: FileHandle?
    private var pumpTask: Task<Void, Never>?
    private var started: Bool = false

    init(
        fixture: URL,
        outputURL: URL,
        framesPerChunk: Int = 1600,
        throwOnStart: (any Error)? = nil
    ) {
        self.fixture = fixture
        self.outputURL = outputURL
        self.framesPerChunk = framesPerChunk
        self.throwOnStart = throwOnStart
        self.pumpFinished = CannedRecorderCompletionSignal()
    }

    func start() throws {
        if let throwOnStart {
            // Signal the one-shot completion before throwing so a
            // scenario that pairs `try? recorder.start()` with
            // `await pumpFinished.wait()` doesn't hang — the pump
            // did not run, but "nothing to pump" and "pumping is
            // done" are indistinguishable to the awaiter, and the
            // latter is the useful one.
            pumpFinished.signal()
            throw throwOnStart
        }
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

    func stop() {
        pumpTask?.cancel()
        lock.withLock {
            try? handle?.synchronize()
            try? handle?.close()
            handle = nil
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
                // Int16 → Float32 [-1, 1] — both the sink and the
                // on-disk format use Float32 (SPEC §6.1).
                var floats = [Float](repeating: 0, count: chunk)
                for i in 0..<chunk {
                    floats[i] = Float(int16Base[frameIndex + i]) / 32767.0
                }
                let sink = lock.withLock { liveSink }
                if let sink {
                    sink(
                        LiveAudioBuffer(
                            samples: floats,
                            channelCount: 1,
                            sampleRate: 16_000,
                            hostTime: mach_absolute_time()
                        ))
                }
                let floatBytes = chunk * MemoryLayout<Float>.size
                floats.withUnsafeBufferPointer { buf in
                    let data = Data(
                        bytes: buf.baseAddress!, count: floatBytes
                    )
                    lock.withLock {
                        try? handle?.write(contentsOf: data)
                    }
                }
                frameIndex += chunk
            }
        }
        pumpFinished.signal()
    }
}
