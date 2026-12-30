// SPEC §10.6 / Issue #53 — quitting rules and dialog copy.

import Foundation
import Testing

@testable import JystAppCore

@Suite("QuitFlow — SPEC §10.6 / Issue #53")
struct QuitFlowTests {
    // MARK: - decide

    @Test("Quitting while recording asks first")
    func recordingAsks() {
        #expect(
            QuitFlow.decide(isRecording: true, isSystemQuit: false, isDialogOpen: false) == .ask)
    }

    @Test("Quitting with no active recording needs no confirmation")
    func notRecordingQuits() {
        #expect(
            QuitFlow.decide(isRecording: false, isSystemQuit: false, isDialogOpen: false)
                == .quitNow)
    }

    @Test(
        "Log out, restart, and shut down never wait, even with the dialog open",
        arguments: [true, false], [true, false])
    func systemQuitNeverWaits(isRecording: Bool, isDialogOpen: Bool) {
        #expect(
            QuitFlow.decide(
                isRecording: isRecording, isSystemQuit: true, isDialogOpen: isDialogOpen)
                == .quitNow)
    }

    @Test("A second quit does not stack a second dialog", arguments: [true, false])
    func secondQuitIgnored(isRecording: Bool) {
        #expect(
            QuitFlow.decide(isRecording: isRecording, isSystemQuit: false, isDialogOpen: true)
                == .ignore)
    }

    // MARK: - step

    @Test(
        "After Transcribe and quit",
        arguments: [
            (QuitFlow.Progress.working, QuitFlow.Step.wait),
            (.finished, .quit),
            (.waitingForModel, .quit),
            (.nothingRecorded, .quitAfterNotice),
            (.failed, .stayOpen(showPopover: true)),
            (.superseded, .stayOpen(showPopover: false)),
        ])
    func stepAfterProgress(progress: QuitFlow.Progress, expected: QuitFlow.Step) {
        #expect(QuitFlow.step(after: progress) == expected)
    }

    // MARK: - Copy

    @Test("Dialog text matches the SPEC §10.6 example")
    func dialogTextMatchesSpec() {
        #expect(
            QuitFlow.dialogText(
                elapsed: 41 * 60 + 59, bundleIdentifier: "us.zoom.xos", isModelDownloaded: true)
                == "Jyst has recorded 41 minutes of this Zoom call. If you quit without "
                + "transcribing, no note will be saved and the audio will be deleted.")
    }

    @Test("Missing speech model adds its line and keeps the deletion warning")
    func dialogTextWithoutModel() {
        let text = QuitFlow.dialogText(
            elapsed: 120, bundleIdentifier: "com.microsoft.teams2", isModelDownloaded: false)
        #expect(text.hasPrefix("Jyst has recorded 2 minutes of this Teams call."))
        #expect(text.contains("the audio will be deleted."))
        #expect(
            text.hasSuffix(
                "The speech model is not downloaded yet, so your note will be created after "
                    + "you download it."))
    }

    @Test("Without a known call app the text does not name a call")
    func dialogTextWithoutCall() {
        let text = QuitFlow.dialogText(
            elapsed: 60, bundleIdentifier: nil, isModelDownloaded: true)
        #expect(text.hasPrefix("Jyst has recorded 1 minute. If you quit"))
    }

    @Test(
        "Durations",
        arguments: [
            (-5.0, "less than a minute"),
            (59.9, "less than a minute"),
            (60.0, "1 minute"),
            (3_599.0, "59 minutes"),
            (3_600.0, "1 hour"),
            (3_660.0, "1 hour 1 minute"),
            (7_500.0, "2 hours 5 minutes"),
        ])
    func durations(elapsed: TimeInterval, expected: String) {
        #expect(QuitFlow.durationText(elapsed) == expected)
    }
}
