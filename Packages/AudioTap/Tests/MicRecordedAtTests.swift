// Written for Jyst; not part of the upstream package (see THIRD-PARTY-NOTICES.md).
@testable import AudioTapLib
@preconcurrency import AVFoundation
import XCTest

/// The live sink is told when the audio was recorded, not only when it was
/// delivered, so a consumer can tell a gap in the audio from a late delivery.
final class MicRecordedAtTests: XCTestCase {
    private final class Received: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [LiveAudioBuffer] = []
        var buffers: [LiveAudioBuffer] {
            lock.withLock { stored }
        }

        func add(_ buffer: LiveAudioBuffer) {
            lock.withLock { stored.append(buffer) }
        }
    }

    func testTheSinkGetsTheRecordingTimeOfALateBuffer() throws {
        let session = ScriptedMicSession()
        let received = Received()
        let makeSession: () -> any MicEngineSessionProviding = { session }
        let sink: LiveAudioSink = { received.add($0) }
        let handler = MicCaptureHandler(outputURL: nil, liveSink: sink, sessionFactory: makeSession)
        try handler.start()
        defer { handler.stop() }

        let recordedAt = mach_absolute_time() - secondsToMachTicks(1.5)
        session.deliver(hostTime: recordedAt, sample: 0.1)

        let buffer = try XCTUnwrap(received.buffers.first)
        XCTAssertEqual(buffer.recordedAt, recordedAt)
        XCTAssertGreaterThanOrEqual(machTicksToSeconds(buffer.hostTime - recordedAt), 1.5)
    }
}
