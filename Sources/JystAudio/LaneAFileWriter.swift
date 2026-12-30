import AudioTapLib
import CoreAudio
import Foundation

/// Writes the microphone's audio to `laneA.pcm` as Int16 LE, and fills missing
/// time with silence so the lane stays in step with Lane B (SPEC §6.1).
///
/// `AudioTap` fills such gaps only in a file it writes itself. Jyst writes this
/// file from the live sink, which gets the audio alone. See issue #70.
///
/// Not thread-safe: `MicRecorder` calls it under its lock.
struct LaneAFileWriter {
    /// Silence is written this many frames at a time, so a long gap does not
    /// have to fit in memory.
    private static let silenceChunk = MicRecorder.sampleRate

    let handle: FileHandle
    private(set) var bytesWritten = 0
    private var timeline: LaneTimeline
    private let writeData: (FileHandle, Data) throws -> Void

    /// `recordingStart` is the host time the recording began at. `writeData`
    /// is for tests, which cannot fill up a disk.
    init(
        handle: FileHandle,
        recordingStart: UInt64,
        writeData: @escaping (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }
    ) {
        self.handle = handle
        self.writeData = writeData
        timeline = LaneTimeline(
            sampleRate: MicRecorder.sampleRate, recordingStart: Self.seconds(recordingStart))
    }

    /// Writes one block, and before it the silence for any time missing since
    /// the last one. Returns how many silent frames that took.
    ///
    /// When a write fails, `bytesWritten` holds what did reach the file, and
    /// the next block makes up the rest as silence.
    @discardableResult
    mutating func write(_ buffer: LiveAudioBuffer) throws -> Int {
        guard !buffer.samples.isEmpty else { return 0 }
        let silence = missingFrames(before: buffer)
        var owed = silence
        while owed > 0 {
            let frames = min(owed, Self.silenceChunk)
            try append([Int16](repeating: 0, count: frames))
            owed -= frames
        }
        try append(buffer.samples.map(Self.int16))
        return silence
    }

    private mutating func missingFrames(before buffer: LiveAudioBuffer) -> Int {
        guard let recordedAt = buffer.recordedAt else { return 0 }
        return timeline.missingFrames(
            before: Self.seconds(recordedAt),
            frames: buffer.samples.count,
            arrivedAt: Self.seconds(buffer.hostTime),
            framesInFile: bytesWritten / MemoryLayout<Int16>.size
        )
    }

    private mutating func append(_ samples: [Int16]) throws {
        let data = samples.withUnsafeBytes { Data($0) }
        do {
            try writeData(handle, data)
        } catch {
            // Part of it may be in the file, even half a sample, which would
            // turn everything after it into noise. Take that part out again.
            try? handle.truncate(atOffset: UInt64(bytesWritten))
            throw error
        }
        bytesWritten += data.count
    }

    /// Float32 [-1, 1] → Int16. Clamps, because the vendored path can go past
    /// 1.0 when it boosts a quiet built-in microphone. NaN and infinity become
    /// silence, since `Int16(_:)` traps on them.
    private static func int16(_ sample: Float) -> Int16 {
        guard sample.isFinite else { return 0 }
        return Int16(max(-1.0, min(1.0, sample)) * 32767)
    }

    private static func seconds(_ hostTime: UInt64) -> Double {
        Double(AudioConvertHostTimeToNanos(hostTime)) / 1e9
    }
}
