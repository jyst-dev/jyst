// Orchestrates one Lane A manual recording from the user's perspective:
// click Start → mic permission (if needed) → write PCM to disk → click
// Stop → finalize the session.json sidecar → back to Idle. The audio
// pipeline lives in JystAudio; the filesystem layout lives in JystCore;
// this class is the SwiftUI-facing glue and is the single source of
// truth for the popover and tray label.

import AppKit
import Foundation
import JystAudio
import JystCore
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
        case error(String)
    }

    private(set) var state: UIState = .idle

    private var recorder: MicRecorder?
    private var session: Session?
    private var tickerTask: Task<Void, Never>?

    /// User clicked the primary action button. State transitions happen
    /// synchronously here so a second rapid click sees the in-progress
    /// state and is ignored — a Task-scheduled flip is not fast enough
    /// to debounce a double-click.
    func tapPrimary() {
        switch state {
        case .idle:
            state = .requestingPermission
            Task { await runStartFlow() }
        case .permissionDenied:
            // User came back from Settings and clicked again — retry the
            // full flow, which also re-queries current permission.
            state = .requestingPermission
            Task { await runStartFlow() }
        case .recording:
            state = .stopping
            Task { await runStopFlow() }
        case .error:
            state = .idle
        case .requestingPermission, .startingUp, .stopping:
            // Operation in progress; ignore.
            break
        }
    }

    /// Called when the menu-bar popover appears. If we are parked in
    /// `.permissionDenied` but the user has flipped the Microphone
    /// toggle in System Settings while we were hidden, drop back to
    /// Idle so the Start button is reachable without an app relaunch.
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

    private func runStartFlow() async {
        // state is already .requestingPermission from tapPrimary.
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
            // Clean up the empty session directory on failure so we do
            // not accumulate orphans under audio/ each time Start fails
            // (mic busy, converter unavailable, disk full, etc.).
            if let createdSession {
                try? FileManager.default.removeItem(at: createdSession.directory)
            }
            state = .error(error.localizedDescription)
        }
    }

    private func runStopFlow() async {
        // state is already .stopping from tapPrimary.
        tickerTask?.cancel()
        tickerTask = nil

        guard let runningSession = session, let runningRecorder = recorder else {
            state = .idle
            return
        }

        do {
            let result = try runningRecorder.stop()
            let endedAt = Date()
            let store = try SessionStore(root: try SessionStore.defaultRoot())
            let finished = store.stop(runningSession, endedAt: endedAt)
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
            state = .idle
        } catch {
            state = .error(error.localizedDescription)
        }

        session = nil
        recorder = nil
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
