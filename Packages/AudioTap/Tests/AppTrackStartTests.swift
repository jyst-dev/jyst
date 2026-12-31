// Written for Jyst; not part of the upstream package (see THIRD-PARTY-NOTICES.md).
@testable import AudioTapLib
import Darwin
import XCTest

/// Where the app track begins, and what long silences do to it. The buffers go through the capture's own write
/// path into a real file, with made-up times.
@available(macOS 14.2, *)
final class AppTrackStartTests: XCTestCase {
    private static let second = 16000
    /// Large enough that no time in a test goes below zero.
    private let start = secondsToMachTicks(100_000)
    private var fd: Int32 = -1

    override func setUp() {
        super.setUp()
        let path = NSTemporaryDirectory() + "track_start_\(UUID().uuidString).f32"
        fd = open(path, O_CREAT | O_RDWR, 0o600)
        XCTAssertGreaterThanOrEqual(fd, 0, "couldn't open temp file")
        addTeardownBlock { [fd] in
            close(fd)
            unlink(path)
        }
    }

    private func ticks(_ seconds: Double) -> UInt64 {
        start + secondsToMachTicks(seconds)
    }

    /// One second of a constant level. 16 kHz mono in, so what goes in is what
    /// is written, but for the few samples the resampler holds back.
    private func deliver(
        _ capture: AppAudioCapture, atSecond second: Double, arrivedAtSecond arrival: Double? = nil,
    ) {
        capture.resampleForwardAndWrite(
            fd: fd, interleaved: [Float](repeating: 0.5, count: Self.second),
            inputRate: Self.second, inputChannels: 1, hostTicks: ticks(second),
            arrivedAt: ticks(arrival ?? second + 1),
        )
    }

    private var framesInFile: Int {
        Int(lseek(fd, 0, SEEK_END)) / MemoryLayout<Float>.size
    }

    /// How long the file is silent before its first sound.
    private func silentFrames() -> Int {
        var piece = [Float](repeating: 0, count: Self.second)
        var frames = 0
        while true {
            let bytes = pread(
                fd, &piece, piece.count * MemoryLayout<Float>.size, off_t(frames * MemoryLayout<Float>.size),
            )
            guard bytes > 0 else { return frames }
            let read = Int(bytes) / MemoryLayout<Float>.size
            if let sound = piece[..<read].firstIndex(where: { abs($0) > 0.01 }) { return frames + sound }
            frames += read
        }
    }

    private func makeCapture(beginning: Bool = true) -> AppAudioCapture {
        let capture = AppAudioCapture(pids: [], outputFileDescriptor: fd)
        if beginning { capture.beginTrack(atHostTicks: start) }
        return capture
    }

    func testALateFirstSoundIsPrecededByTheWait() {
        let capture = makeCapture()
        deliver(capture, atSecond: 4.25)
        XCTAssertEqual(Double(silentFrames()), 4.25 * Double(Self.second), accuracy: 100)
        deliver(capture, atSecond: 5.25)
        XCTAssertEqual(Double(framesInFile), 6.25 * Double(Self.second), accuracy: 200)
    }

    func testAnImmediateFirstSoundIsNotDelayed() {
        deliver(makeCapture(), atSecond: 0)
        XCTAssertLessThan(silentFrames(), 100)
        XCTAssertEqual(Double(framesInFile), Double(Self.second), accuracy: 100)
    }

    /// Longer than the 600 s above which a gap counts as a corrupt timestamp.
    func testAnHourOfWaitingIsKept() {
        deliver(makeCapture(), atSecond: 3600.5)
        XCTAssertEqual(Double(silentFrames()), 3600.5 * Double(Self.second), accuracy: 100)
    }

    /// The tap stops while the app plays nothing, as between two calls.
    func testALongSilenceMidRecordingIsKept() {
        let capture = makeCapture()
        deliver(capture, atSecond: 0)
        deliver(capture, atSecond: 1200)
        deliver(capture, atSecond: 1201)
        XCTAssertEqual(Double(framesInFile), 1202 * Double(Self.second), accuracy: 200)
    }

    /// The first sound must not wait for the silence before it.
    func testALongWaitIsNotWrittenOut() {
        let capture = makeCapture()
        var bytesWritten = 0
        capture.trackWriter.writeBytes = { fd, data, count in
            bytesWritten += count
            return Darwin.write(fd, data, count)
        }
        deliver(capture, atSecond: 3600)
        XCTAssertLessThanOrEqual(bytesWritten, Self.second * MemoryLayout<Float>.size)
        XCTAssertEqual(Double(framesInFile), 3601 * Double(Self.second), accuracy: 200)
    }

    func testABadTimestampAddsNoMoreThanTheTimeThatPassed() {
        deliver(makeCapture(), atSecond: 80000, arrivedAtSecond: 3)
        XCTAssertLessThanOrEqual(silentFrames(), 3 * Self.second + 100)
    }

    func testWithoutAStartTheTrackBeginsAtTheFirstSound() {
        deliver(makeCapture(beginning: false), atSecond: 4.25)
        XCTAssertLessThan(silentFrames(), 100)
    }
}
