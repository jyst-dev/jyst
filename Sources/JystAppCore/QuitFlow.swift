// Pure rules and copy for quitting Jyst (SPEC §10.6, Issue #53).
//
// `AppDelegate` owns the dialog and `RecordingCoordinator` owns the
// recorders; both live in the Xcode-only app target. The decisions
// sit here so `swift test` can reach them, because a wrong one either
// loses a call or holds up a log out.

import Foundation

public enum QuitFlow {
    /// How to answer a request to quit.
    public enum Decision: Sendable, Equatable {
        case quitNow
        case ask
        /// The dialog is already open and waiting for an answer.
        case ignore
    }

    /// Log out, restart, and shut down never wait for the dialog, even
    /// when it is already open: the audio on disk is kept instead.
    public static func decide(
        isRecording: Bool, isSystemQuit: Bool, isDialogOpen: Bool
    ) -> Decision {
        if isSystemQuit { return .quitNow }
        if isDialogOpen { return .ignore }
        return isRecording ? .ask : .quitNow
    }

    /// Where the app is after the user chose **Transcribe and quit**.
    public enum Progress: Sendable, Equatable {
        /// Stopping the recorders or transcribing.
        case working
        /// The note is saved, or the user discarded the recording.
        case finished
        case nothingRecorded
        /// The audio waits on disk for the speech models.
        case waitingForModel
        case failed
        /// The user moved on, e.g. started another recording.
        case superseded
    }

    public enum Step: Sendable, Equatable {
        case wait
        case quit
        /// Leave “Nothing recorded” up long enough to read, then quit.
        case quitAfterNotice
        /// Forget the pending quit. `showPopover` is true when there is
        /// a problem the user has to see.
        case stayOpen(showPopover: Bool)
    }

    public static func step(after progress: Progress) -> Step {
        switch progress {
        case .working: return .wait
        case .finished, .waitingForModel: return .quit
        case .nothingRecorded: return .quitAfterNotice
        case .failed: return .stayOpen(showPopover: true)
        case .superseded: return .stayOpen(showPopover: false)
        }
    }

    // MARK: - Dialog copy

    public static let dialogTitle = "Quit while recording?"

    public static func dialogText(
        elapsed: TimeInterval, bundleIdentifier: String?, isModelDownloaded: Bool
    ) -> String {
        let call = callName(for: bundleIdentifier).map { " of this \($0) call" } ?? ""
        var text =
            "Jyst has recorded \(durationText(elapsed))\(call). If you quit without "
            + "transcribing, no note will be saved and the audio will be deleted."
        if !isModelDownloaded {
            text +=
                "\n\nThe speech model is not downloaded yet, so your note will be "
                + "created after you download it."
        }
        return text
    }

    /// Whole minutes, rounded down so the dialog never claims more than
    /// was recorded.
    static func durationText(_ elapsed: TimeInterval) -> String {
        let minutes = Int(max(0, elapsed) / 60)
        guard minutes > 0 else { return "less than a minute" }
        let hours = minutes / 60
        let parts = [(hours, "hour"), (minutes % 60, "minute")]
        return
            parts
            .filter { $0.0 > 0 }
            .map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
            .joined(separator: " ")
    }

    private static func callName(for bundleIdentifier: String?) -> String? {
        switch bundleIdentifier {
        case "us.zoom.xos": return "Zoom"
        case "com.microsoft.teams2": return "Teams"
        default: return nil
        }
    }
}
