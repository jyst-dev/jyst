import Foundation
import Testing

@testable import JystAudio

private func makeTempURL(_ name: String = "laneA.pcm") -> URL {
    let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    let dir = base.appendingPathComponent("jyst-mic-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(
        at: dir,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
    )
    return dir.appendingPathComponent(name, isDirectory: false)
}

@Test func initialStateIsIdle() {
    let recorder = MicRecorder(outputURL: makeTempURL())
    #expect(recorder.state == .idle)
}

@Test func outputURLIsPreserved() {
    let url = makeTempURL("some-name.pcm")
    let recorder = MicRecorder(outputURL: url)
    #expect(recorder.outputURL == url)
}

@Test func stopBeforeStartThrowsNotRunning() {
    let recorder = MicRecorder(outputURL: makeTempURL())
    #expect(throws: MicRecorder.Error.notRunning) {
        _ = try recorder.stop()
    }
}

@Test func startFailsWhenParentDirectoryIsMissing() {
    // Build an output URL under a directory that does not exist. The
    // hardware path (AVAudioEngine) is never reached; _start fails at
    // the FileManager.createFile step and surfaces fileCreationFailed.
    let missingDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent(
            "jyst-mic-tests-\(UUID().uuidString)/does/not/exist",
            isDirectory: true
        )
    let url = missingDir.appendingPathComponent("laneA.pcm", isDirectory: false)
    let recorder = MicRecorder(outputURL: url)
    do {
        try recorder.start()
        Issue.record("start() should have thrown for a missing parent directory")
    } catch let MicRecorder.Error.fileCreationFailed(path) {
        #expect(path == url.path)
    } catch {
        Issue.record("expected .fileCreationFailed, got \(error)")
    }
    #expect(recorder.state == .idle)
}

@Test func publicAudioConstantsMatchSpecSection3() {
    #expect(MicRecorder.sampleRate == 16_000)
    #expect(MicRecorder.channels == 1)
    #expect(MicRecorder.bitDepth == 16)
}
