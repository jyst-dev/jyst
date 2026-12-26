// Orchestrates one Lane A manual recording from the user's perspective:
// click Start → mic permission (if needed) → write PCM to disk → click
// Stop → finalize the session.json sidecar → transcribe (downloading
// the speech model first if needed) → write a Markdown note → Note
// saved. The audio pipeline lives in JystAudio; the filesystem layout
// and transcription pipeline live in JystCore / JystTranscription; this
// class is the SwiftUI-facing glue and the single source of truth for
// the popover and tray label.

import AppKit
import Foundation
import JystAudio
import JystCore
import JystTranscription
import Observation
import SwiftUI

@MainActor
@Observable
final class RecordingCoordinator {
    enum UIState: Sendable, Equatable {
        case idle
        case requestingPermission
        case permissionDenied
        case startingUp
        case recording(startedAt: Date, elapsed: TimeInterval)
        case stopping
        case speechModelNeeded(session: Session, approximateBytes: Int64)
        case downloadingModel(session: Session, progress: Double)
        case transcribing(session: Session)
        case noteSaved(noteURL: URL)
        case nothingRecorded
        case error(String)
    }

    private(set) var state: UIState = .idle
    private(set) var showsDiscardConfirmation: Bool = false

    private var recorder: MicRecorder?
    private var session: Session?
    private var tickerTask: Task<Void, Never>?
    private var transcribeTask: Task<Void, Never>?
    private let speechModel = SpeechModel()

    /// User clicked the primary action button. State transitions
    /// happen synchronously so a second rapid click lands on the
    /// in-progress state and is ignored.
    func tapPrimary() {
        switch state {
        case .idle, .noteSaved, .nothingRecorded:
            state = .requestingPermission
            Task { await runStartFlow() }
        case .permissionDenied:
            state = .requestingPermission
            Task { await runStartFlow() }
        case .recording:
            state = .stopping
            Task { await runStopFlow() }
        case .error:
            state = .idle
        case .requestingPermission, .startingUp, .stopping,
            .speechModelNeeded, .downloadingModel, .transcribing:
            break
        }
    }

    /// Called when the menu-bar popover appears. If we are parked in
    /// `.permissionDenied` but the user has flipped the Microphone
    /// toggle in System Settings while we were hidden, drop back to
    /// Idle so the Start button is reachable without a relaunch.
    func popoverDidAppear() {
        if case .permissionDenied = state, MicPermission.current() == .authorized {
            state = .idle
        }
    }

    func openMicrophoneSettings() {
        guard
            let url = URL(
                string:
                    "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone"
            )
        else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    func dismissError() {
        state = .idle
    }

    // MARK: - Speech-model-needed actions

    /// User clicked Download in the "Speech model needed" state.
    func tapDownloadSpeechModel() {
        guard case .speechModelNeeded(let session, _) = state else { return }
        state = .downloadingModel(session: session, progress: 0)
        transcribeTask = Task { await runDownloadThenTranscribe(session: session) }
    }

    /// User clicked Not now in the "Speech model needed" state. The
    /// audio stays on disk per SPEC §10.5 ("comes back next time").
    /// v0.1.0 does not yet auto-resurface it on the next launch —
    /// tracked as a known gap.
    func tapDismissSpeechModelPrompt() {
        guard case .speechModelNeeded = state else { return }
        state = .idle
    }

    // MARK: - Transcription cancel

    func tapCancelTranscription() {
        guard case .transcribing = state else { return }
        showsDiscardConfirmation = true
    }

    func confirmDiscardRecording() {
        showsDiscardConfirmation = false
        guard case .transcribing(let session) = state else { return }
        transcribeTask?.cancel()
        transcribeTask = nil
        try? FileManager.default.removeItem(at: session.directory)
        state = .idle
    }

    func dismissDiscardConfirmation() {
        showsDiscardConfirmation = false
    }

    // MARK: - Note-saved actions

    func openSavedNote() {
        guard case .noteSaved(let url) = state else { return }
        NSWorkspace.shared.open(url)
    }

    func revealSavedNoteInFinder() {
        guard case .noteSaved(let url) = state else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Flows

    private func runStartFlow() async {
        let current = MicPermission.current()
        let permission: MicPermission =
            current == .authorized ? current : await MicPermission.request()
        guard permission == .authorized else {
            state = .permissionDenied
            return
        }

        state = .startingUp
        var createdSession: Session?
        do {
            let store = try SessionStore(root: try SessionStore.defaultRoot())
            let newSession = try store.createSession()
            createdSession = newSession
            let newRecorder = MicRecorder(outputURL: store.laneAURL(for: newSession))
            try newRecorder.start()
            session = newSession
            recorder = newRecorder
            let startedAt = newSession.startedAt
            state = .recording(startedAt: startedAt, elapsed: 0)
            startTicker(from: startedAt)
        } catch {
            if let createdSession {
                try? FileManager.default.removeItem(at: createdSession.directory)
            }
            state = .error(error.localizedDescription)
        }
    }

    private func runStopFlow() async {
        tickerTask?.cancel()
        tickerTask = nil

        guard let runningSession = session, let runningRecorder = recorder else {
            state = .idle
            return
        }
        session = nil
        recorder = nil

        let finished: Session
        do {
            let result = try runningRecorder.stop()
            let endedAt = Date()
            let store = try SessionStore(root: try SessionStore.defaultRoot())
            finished = store.stop(runningSession, endedAt: endedAt)
            let metadata = SessionMetadata(
                sessionID: finished.id,
                startedAt: finished.startedAt,
                endedAt: endedAt,
                laneA: SessionMetadata.LaneAudio(
                    path: "laneA.pcm",
                    sampleRate: MicRecorder.sampleRate,
                    channels: MicRecorder.channels,
                    bitDepth: MicRecorder.bitDepth,
                    byteOrder: .littleEndian,
                    encoding: .pcmInt,
                    bytesWritten: result.bytesWritten
                )
            )
            try store.writeMetadata(metadata, for: finished)
        } catch {
            state = .error(error.localizedDescription)
            return
        }

        if SpeechModel.isDownloaded() {
            state = .transcribing(session: finished)
            transcribeTask = Task { await runTranscribe(session: finished) }
        } else {
            state = .speechModelNeeded(
                session: finished,
                approximateBytes: SpeechModel.approximateDownloadBytes
            )
        }
    }

    private func runDownloadThenTranscribe(session: Session) async {
        do {
            _ = try await speechModel.prepare(onProgress: { [weak self] fraction in
                Task { @MainActor [weak self] in
                    guard let self, case .downloadingModel = self.state else { return }
                    self.state = .downloadingModel(session: session, progress: fraction)
                }
            })
        } catch {
            state = .error(error.localizedDescription)
            return
        }
        state = .transcribing(session: session)
        await runTranscribe(session: session)
    }

    private func runTranscribe(session: Session) async {
        let laneAURL = session.directory.appendingPathComponent(
            "laneA.pcm", isDirectory: false
        )
        let transcriber = Transcriber(model: speechModel)

        let transcript: Transcript
        do {
            transcript = try await transcriber.transcribeLaneA(pcmFile: laneAURL)
        } catch is CancellationError {
            return  // state was already updated by confirmDiscardRecording
        } catch {
            state = .error(error.localizedDescription)
            return
        }

        if transcript.isEmpty {
            // SPEC §6.3: no-speech captures are discarded immediately.
            try? FileManager.default.removeItem(at: session.directory)
            state = .nothingRecorded
            return
        }

        do {
            let note = try writeMarkdownNote(for: session, transcript: transcript)
            state = .noteSaved(noteURL: note.url)
        } catch {
            state = .error(error.localizedDescription)
        }
    }

    private func writeMarkdownNote(
        for session: Session, transcript: Transcript
    ) throws -> NoteWriter.Note {
        let notesDir = try NotesDirectory.defaultPath()
        try NotesDirectory.ensureExists(notesDir)
        let writer = NoteWriter(notesDirectory: notesDir)

        let duration = session.duration ?? 0
        let durationMinutes = Int((duration / 60).rounded(.up))

        let speakerNames = transcript.speakers.map(\.displayName)
        let app = "Jyst"

        let frontMatter = NoteWriter.FrontMatter(
            date: session.startedAt,
            durationMinutes: durationMinutes,
            app: app,
            speakers: speakerNames,
            language: "en"
        )
        let context = MarkdownTemplate.Context(
            meetingDate: Self.formattedDate(session.startedAt),
            meetingTime: Self.formattedTime(session.startedAt),
            durationMinutes: durationMinutes,
            app: app,
            language: "en",
            speakers: speakerNames,
            transcript: transcript.markdownBody()
        )
        let body = MarkdownTemplate.default.render(context)
        return try writer.write(frontMatter: frontMatter, body: body)
    }

    private static func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func formattedTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private func startTicker(from startedAt: Date) {
        tickerTask?.cancel()
        tickerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, case .recording = self.state else { return }
                    self.state = .recording(
                        startedAt: startedAt,
                        elapsed: Date().timeIntervalSince(startedAt)
                    )
                }
            }
        }
    }
}
