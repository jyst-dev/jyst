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
        case downloadPaused(session: Session)
        case transcribing(session: Session)
        case nothingRecorded
        case error(String)
    }

    private(set) var state: UIState = .idle
    private(set) var showsDiscardConfirmation: Bool = false

    /// The most recent successful note that the user has not yet
    /// opened via the Notes menu item. `nil` after they click Notes,
    /// or when the previously-stored path no longer exists on disk.
    /// A new successful transcribe overwrites rather than accumulates
    /// — the dot points at the newest note, not a count.
    private(set) var latestUnreadNoteURL: URL?

    private var recorder: MicRecorder?
    private var session: Session?
    private var tickerTask: Task<Void, Never>?
    private var transcribeTask: Task<Void, Never>?
    private let speechModel = SpeechModel()

    /// Set to `true` when the user leaves the popover while the state
    /// is `.nothingRecorded` — the live-render (popover open through
    /// the stop+transcribe flow) or the first popover appearance was
    /// enough. The next popover appearance resets state to `.idle` so
    /// the row doesn't linger across sessions.
    private var nothingRecordedShown: Bool = false

    private static let latestUnreadNoteDefaultsKey = "dev.jyst.latestUnreadNoteURL"

    init() {
        if let path = UserDefaults.standard.string(forKey: Self.latestUnreadNoteDefaultsKey),
            FileManager.default.fileExists(atPath: path)
        {
            self.latestUnreadNoteURL = URL(fileURLWithPath: path)
        } else {
            // Clean up a stale pointer so a moved/deleted note does
            // not leave an orphaned key sitting in UserDefaults.
            UserDefaults.standard.removeObject(forKey: Self.latestUnreadNoteDefaultsKey)
        }
    }

    /// User clicked the primary action button. State transitions
    /// happen synchronously so a second rapid click lands on the
    /// in-progress state and is ignored.
    func tapPrimary() {
        switch state {
        case .idle, .nothingRecorded:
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
            .speechModelNeeded, .downloadingModel, .downloadPaused,
            .transcribing:
            break
        }
    }

    /// Called when the menu-bar popover appears. Two concerns:
    ///   1. If we are parked in `.permissionDenied` but the user has
    ///      flipped the Microphone toggle in System Settings while we
    ///      were hidden, drop back to Idle so the Start button is
    ///      reachable without a relaunch.
    ///   2. The "Nothing recorded" row is sticky — once the user has
    ///      left the popover with it visible (`popoverDidDisappear`
    ///      sets `nothingRecordedShown`), the next appearance resets
    ///      to Idle so the row does not linger.
    func popoverDidAppear() {
        if case .permissionDenied = state, MicPermission.current() == .authorized {
            state = .idle
        }
        if case .nothingRecorded = state, nothingRecordedShown {
            state = .idle
        }
    }

    /// Called when the menu-bar popover disappears. If we are parked
    /// in `.nothingRecorded`, record that the user has seen the
    /// notice so the next appearance can reset to Idle. This handles
    /// both the "popover open across the stop+transcribe flow" case
    /// and the "popover opened after the fact" case with a single
    /// one-shot flag.
    func popoverDidDisappear() {
        if case .nothingRecorded = state {
            nothingRecordedShown = true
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
        transcribeTask?.cancel()
        transcribeTask = nil
        state = .idle
    }

    /// User clicked Try again from the Download-paused state.
    func tapRetryDownload() {
        guard case .downloadPaused(let session) = state else { return }
        state = .downloadingModel(session: session, progress: 0)
        transcribeTask = Task { await runDownloadThenTranscribe(session: session) }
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

    // MARK: - Notes menu item

    /// User clicked the Notes item in the popover. If there is an
    /// unread note, reveal it in Finder; otherwise open the notes
    /// folder. Either way, clear the unread-note indicator — the
    /// user has been told where to look. If the notes folder cannot
    /// be resolved (unresolvable Documents directory, extremely rare
    /// on macOS) we still clear the indicator but skip the open.
    func tapNotes() {
        if let url = latestUnreadNoteURL, FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else if let notesDirectory = try? NotesDirectory.configuredPath() {
            NSWorkspace.shared.open(notesDirectory)
        }
        setLatestUnreadNoteURL(nil)
    }

    private func setLatestUnreadNoteURL(_ url: URL?) {
        latestUnreadNoteURL = url
        if let url {
            UserDefaults.standard.set(url.path, forKey: Self.latestUnreadNoteDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.latestUnreadNoteDefaultsKey)
        }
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
        // FluidAudio can fire many progress ticks per second. Funnel
        // them through one AsyncStream so the main actor receives
        // one serialized update loop instead of thousands of tiny
        // Tasks, and snap to monotonic fractions so a late-delivered
        // callback cannot push the bar backward.
        let (stream, continuation) = AsyncStream<Double>.makeStream(
            of: Double.self, bufferingPolicy: .bufferingNewest(1))

        let drain = Task { @MainActor [weak self] in
            var lastFraction: Double = 0
            for await fraction in stream {
                guard let self, case .downloadingModel = self.state else { return }
                let clamped = max(lastFraction, min(1.0, fraction))
                lastFraction = clamped
                self.state = .downloadingModel(session: session, progress: clamped)
            }
        }

        do {
            _ = try await speechModel.downloadAndLoad(
                onProgress: { fraction in
                    continuation.yield(fraction)
                })
        } catch {
            continuation.finish()
            await drain.value
            state = .downloadPaused(session: session)
            return
        }
        continuation.finish()
        await drain.value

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
        } catch SpeechModel.Error.cacheMissing {
            // Rare race: the cache went away between isDownloaded()
            // and transcribeLaneA(). Fall back to the download prompt.
            state = .speechModelNeeded(
                session: session,
                approximateBytes: SpeechModel.approximateDownloadBytes
            )
            return
        } catch {
            state = .error(error.localizedDescription)
            return
        }

        // If the user clicked Discard between transcribeLaneA
        // returning and the write below, confirmDiscardRecording has
        // already set state to .idle and removed session.directory.
        // Honor that and skip the note entirely.
        guard case .transcribing = state else { return }
        if Task.isCancelled { return }

        if transcript.isEmpty {
            // SPEC §6.3: no-speech captures are discarded immediately.
            try? FileManager.default.removeItem(at: session.directory)
            nothingRecordedShown = false
            state = .nothingRecorded
            return
        }

        let note: NoteWriter.Note
        do {
            note = try writeMarkdownNote(for: session, transcript: transcript)
        } catch {
            state = .error(error.localizedDescription)
            return
        }

        // Race window: discard could land in the sub-millisecond gap
        // between createFile returning and this assignment. If so,
        // remove the just-created note so the user does not see a
        // ghost file in ~/Documents/Jyst/.
        guard case .transcribing = state else {
            try? FileManager.default.removeItem(at: note.url)
            return
        }
        setLatestUnreadNoteURL(note.url)
        state = .idle
    }

    private func writeMarkdownNote(
        for session: Session, transcript: Transcript
    ) throws -> NoteWriter.Note {
        let notesDir = try NotesDirectory.configuredPath()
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
        // SPEC §9.3 example heading is "Zoom - 2026-12-24 10-00"
        // (filename-shape time), so {MEETING_TIME} uses HH-mm.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH-mm"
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
