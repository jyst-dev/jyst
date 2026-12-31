import AudioTapLib
import CoreAudio
import Foundation
import Testing

@testable import JystAudio

/// Lane A keeps real time (SPEC §6.1, issue #70): blocks go through the shipped
/// file writer with made-up times, and the bytes in the file are checked.
@Suite struct LaneAFileWriterTests {
    private static let rate = 16_000
    private static let blockFrames = 1_600
    private static let blockSeconds = 0.1

    /// A writer on a temporary file. `block` records 0.1 s of a level.
    private final class Lane {
        let url: URL
        var writer: LaneAFileWriter

        init(
            writeData: @escaping (FileHandle, Data) throws -> Void = {
                try $0.write(contentsOf: $1)
            }
        ) throws {
            url = FileManager.default.temporaryDirectory
                .appendingPathComponent("lane-a-\(UUID().uuidString).pcm")
            try Data().write(to: url)
            writer = LaneAFileWriter(
                handle: try FileHandle(forWritingTo: url), recordingStart: Self.ticks(0),
                writeData: writeData)
        }

        deinit {
            try? writer.handle.close()
            try? FileManager.default.removeItem(at: url)
        }

        /// `recordedAt` and `arrivedAt` are seconds into the recording. A block
        /// normally arrives as soon as it is complete.
        @discardableResult
        func block(
            recordedAt: Double?, arrivedAt: Double? = nil, level: Float = 0.5
        ) throws -> Int {
            let arrival = arrivedAt ?? (recordedAt ?? 0) + LaneAFileWriterTests.blockSeconds
            return try writer.write(
                LiveAudioBuffer(
                    samples: [Float](repeating: level, count: LaneAFileWriterTests.blockFrames),
                    channelCount: 1,
                    sampleRate: LaneAFileWriterTests.rate,
                    hostTime: Self.ticks(arrival),
                    recordedAt: recordedAt.map(Self.ticks)
                ))
        }

        func samples() throws -> [Int16] {
            try Data(contentsOf: url).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        }

        /// Well after boot, so no time in a test goes below zero.
        private static func ticks(_ seconds: Double) -> UInt64 {
            AudioConvertNanosToHostTime(UInt64((1_000 + seconds) * 1e9))
        }
    }

    /// Within a couple of samples: host times are rounded to clock ticks.
    private func isNear(_ frames: Int, seconds: Double) -> Bool {
        abs(frames - Int((seconds * Double(Self.rate)).rounded())) <= 2
    }

    @Test func aSlowMicrophoneChangeBecomesSilence() throws {
        let lane = try Lane()
        for index in 0..<10 { try lane.block(recordedAt: Double(index) * 0.1, level: 0.25) }
        try lane.block(recordedAt: 6.0, level: 0.75)

        let samples = try lane.samples()
        #expect(isNear(samples.count, seconds: 6.1))
        let resumes = try #require(samples.lastIndex(of: 0)) + 1
        #expect(isNear(resumes, seconds: 6.0))
        #expect(samples[..<16_000].allSatisfy { $0 == Int16(0.25 * 32767) })
        #expect(samples[16_000..<resumes].allSatisfy { $0 == 0 })
        #expect(lane.writer.bytesWritten == samples.count * 2)
    }

    @Test func gapsTooSmallToFillAreMadeUpOnceTheyAddUp() throws {
        let lane = try Lane()
        var filled: [Int] = []
        // Each block starts 0.02 s later than the last one ended.
        for index in 0..<20 { filled.append(try lane.block(recordedAt: Double(index) * 0.12)) }

        #expect(filled[1] == 0 && filled[2] == 0)
        #expect(filled.contains { $0 > 0 })
        let end = 19 * 0.12 + Self.blockSeconds
        let short = end - Double(try lane.samples().count) / Double(Self.rate)
        #expect(short >= -0.001 && short < LaneTimeline.tolerance)
    }

    @Test func audioThatArrivesLateIsNotAGap() throws {
        let lane = try Lane()
        for index in 0..<5 { try lane.block(recordedAt: Double(index) * 0.1) }
        // Held up for 1.5 s, then everything at once.
        for index in 5..<20 {
            #expect(try lane.block(recordedAt: Double(index) * 0.1, arrivedAt: 2.0) == 0)
        }
        #expect(try lane.samples().count == 20 * Self.blockFrames)
    }

    @Test func aFirstBlockThatArrivesLateStillStartsTheLaneWhenItWasRecorded() throws {
        let lane = try Lane()
        try lane.block(recordedAt: 0, arrivedAt: 1.5)
        try lane.block(recordedAt: 5)
        #expect(isNear(try lane.samples().count, seconds: 5.1))
    }

    @Test func aMicrophoneThatTakesSecondsToStartLeavesSilenceNotAnEarlyLane() throws {
        let lane = try Lane()
        #expect(isNear(try lane.block(recordedAt: 6), seconds: 6))
        #expect(isNear(try lane.samples().count, seconds: 6.1))
    }

    @Test func aFirstBlockThatBeganJustBeforeTheRecordingAddsNothing() throws {
        let lane = try Lane()
        #expect(try lane.block(recordedAt: -0.08) == 0)
        #expect(try lane.block(recordedAt: 0.02) == 0)
    }

    /// A full disk can take part of a block, here ending in half a sample.
    @Test func aWriteThatFailsPartwayLeavesNoTraceAndIsMadeUpAsSilence() throws {
        struct DiskFull: Error {}
        nonisolated(unsafe) var isFull = false
        let lane = try Lane { handle, data in
            guard isFull else { return try handle.write(contentsOf: data) }
            try handle.write(contentsOf: data.prefix(1_001))
            throw DiskFull()
        }
        try lane.block(recordedAt: 0, level: 0.25)
        isFull = true
        for index in 1..<5 {
            #expect(throws: DiskFull.self) { try lane.block(recordedAt: Double(index) * 0.1) }
        }
        isFull = false
        try lane.block(recordedAt: 0.5, level: 0.75)

        let samples = try lane.samples()
        #expect(isNear(samples.count, seconds: 0.6))
        #expect(samples.prefix(1_600).allSatisfy { $0 == Int16(0.25 * 32767) })
        #expect(samples.suffix(1_600).allSatisfy { $0 == Int16(0.75 * 32767) })
        #expect(samples.dropFirst(1_600).dropLast(1_600).allSatisfy { $0 == 0 })
    }

    @Test func aTimestampFromTheFutureAddsNoMoreThanTheTimeThatPassed() throws {
        let lane = try Lane()
        try lane.block(recordedAt: 0)
        #expect(try lane.block(recordedAt: 100_000, arrivedAt: 0.2) == 0)
        #expect(try lane.block(recordedAt: 0.2) == 0)
    }

    @Test func aBadFirstTimestampDoesNotPadTheRestOfTheLane() throws {
        let lane = try Lane()
        try lane.block(recordedAt: -900, arrivedAt: 0.1)
        try lane.block(recordedAt: 0.1)
        let seconds = Double(try lane.samples().count) / Double(Self.rate)
        #expect(seconds <= LaneTimeline.maxFirstBlockDelay + 0.21)
    }

    @Test func aBlockWithNoRecordingTimeIsWrittenAsItIs() throws {
        let lane = try Lane()
        try lane.block(recordedAt: 0)
        #expect(try lane.block(recordedAt: nil, arrivedAt: 9) == 0)
        #expect(try lane.samples().count == 2 * Self.blockFrames)
    }

    /// An hour of ordinary recording, with the small errors real clocks have:
    /// nothing may be inserted, or every recording would have clicks in it.
    @Test func anOrdinaryRecordingGetsNoSilence() {
        var timeline = LaneTimeline(sampleRate: Self.rate, recordingStart: 1_000)
        // The resampler holds back a few samples of the first block.
        var framesInFile = 0
        var inserted = 0
        for index in 0..<36_000 {
            let frames = index == 0 ? Self.blockFrames - 40 : Self.blockFrames
            let jitter = Double(index % 7 - 3) * 0.0005
            // 10 parts per million slow.
            let recordedAt = 1_000 + Double(index) * Self.blockSeconds * 1.00001 + jitter
            inserted += timeline.missingFrames(
                before: recordedAt, frames: frames,
                arrivedAt: recordedAt + Self.blockSeconds + 0.02, framesInFile: framesInFile
            )
            framesInFile += frames
        }
        #expect(inserted == 0)
    }

    @Test func samplesAreConvertedAsBefore() throws {
        let lane = try Lane()
        try lane.writer.write(
            LiveAudioBuffer(
                samples: [0, 1, -1, 1.5, -1.5, .nan, .infinity, 0.5], channelCount: 1,
                sampleRate: Self.rate, hostTime: 0))
        #expect(
            try lane.samples() == [0, 32767, -32767, 32767, -32767, 0, 0, Int16(0.5 * 32767)])
    }
}
