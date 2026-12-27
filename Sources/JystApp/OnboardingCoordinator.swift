// Drives the Getting Started window. Tracks the status of each of the
// four SPEC §10.10 rows (Microphone, System Audio Recording, Speech
// model, Save notes in), writes `onboardingCompleted` to UserDefaults
// when the user clicks Done, and polls permissions on window focus so
// a trip to System Settings is reflected without a relaunch.
//
// System Audio Recording stays in `.notCheckedYet` by default until
// Lane B lands with a real probe — SPEC §10.10 and §10.9 both allow
// this state and Done is enabled while sys audio is in it.

import AppKit
import Foundation
import JystAudio
import JystCore
import JystTranscription
import Observation

@MainActor
@Observable
final class OnboardingCoordinator {
    enum RowStatus: Sendable, Equatable {
        case needed
        case inProgress
        case allowed
        case denied
        case notCheckedYet
        case downloadingModel(fraction: Double)
        case downloadPaused
    }

    private(set) var microphone: RowStatus = .needed
    private(set) var systemAudio: RowStatus = .notCheckedYet
    private(set) var speechModel: RowStatus = .needed
    private(set) var notesFolder: URL

    /// Flat key matching the dev-reset command documented in
    /// CONTRIBUTING.md: `defaults delete dev.jyst.Jyst onboardingCompleted`.
    /// The bundle ID is the UserDefaults domain, so the key itself
    /// must stay bare (no namespacing).
    static let onboardingCompletedKey = "onboardingCompleted"

    private let speechModelInstance: SpeechModel
    private var downloadTask: Task<Void, Never>?

    /// Bumped on every `startDownload`. In-flight tasks that lose
    /// their generation race (user cancels and restarts) must not
    /// write to `speechModel` — otherwise a stale catch block from
    /// the previous attempt can snap the row back to `.downloadPaused`
    /// while the new attempt is actively running.
    private var downloadGeneration: Int = 0

    /// True once the user has clicked Done. The App scene observes
    /// this via UserDefaults to dismiss the window.
    var isCompleted: Bool {
        UserDefaults.standard.bool(forKey: Self.onboardingCompletedKey)
    }

    /// Done is enabled when both permissions are resolved (allowed,
    /// or in sys audio's case "Not checked yet" which SPEC §10.10
    /// treats as permissive) and the speech model is downloaded.
    /// The save folder is the only optional gate.
    var canFinish: Bool {
        microphone == .allowed
            && (systemAudio == .allowed || systemAudio == .notCheckedYet)
            && speechModel == .allowed
    }

    init(speechModel: SpeechModel = SpeechModel()) {
        self.speechModelInstance = speechModel
        switch MicPermission.current() {
        case .authorized: self.microphone = .allowed
        case .denied: self.microphone = .denied
        case .notDetermined: self.microphone = .needed
        }
        if SpeechModel.isDownloaded() {
            self.speechModel = .allowed
        }
        if let folder = try? NotesDirectory.configuredPath() {
            self.notesFolder = folder
        } else {
            // NotesDirectory.configuredPath() only throws if the
            // user's Documents directory is unresolvable and no
            // override is set — vanishingly rare on macOS. Fall back
            // to the canonical path so the row still renders.
            self.notesFolder = URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Documents/Jyst", isDirectory: true)
        }
    }

    /// Called from the window's `onAppear` and on `didBecomeKey`. A
    /// user who opens System Settings to grant mic access and comes
    /// back should see the row flip without having to click again.
    func refresh() {
        switch MicPermission.current() {
        case .authorized:
            microphone = .allowed
        case .denied:
            microphone = .denied
        case .notDetermined:
            if case .inProgress = microphone {
                // Keep the spinner while the user is still responding
                // to the system prompt.
            } else {
                microphone = .needed
            }
        }

        // Speech model: let an in-flight download finish on its own;
        // don't flip the row out from under the progress bar. If the
        // cache is already present, reflect that.
        switch speechModel {
        case .downloadingModel, .allowed:
            break
        default:
            if SpeechModel.isDownloaded() {
                speechModel = .allowed
            }
        }
        // System audio stays `.notCheckedYet` by design until Lane B.
    }

    // MARK: - Row actions

    func tapMicrophoneAction() {
        switch microphone {
        case .allowed:
            break
        case .denied:
            openPrivacyPane("Privacy_Microphone")
        case .needed, .inProgress:
            microphone = .inProgress
            Task {
                let result = await MicPermission.request()
                microphone = result == .authorized ? .allowed : .denied
            }
        case .notCheckedYet, .downloadingModel, .downloadPaused:
            // These states are not valid for the microphone row.
            break
        }
    }

    func tapSystemAudioAction() {
        // Lane B isn't wired yet, so we can't probe. Direct the user
        // to the Privacy pane — grants made here are effective when
        // Lane B lands. The exact pane anchor varies across macOS
        // versions; the fallback is the Privacy & Security root.
        openPrivacyPane("Privacy_SystemAudioCapture")
    }

    func tapModelDownload() {
        switch speechModel {
        case .needed, .downloadPaused:
            startDownload()
        case .allowed, .inProgress, .downloadingModel, .denied, .notCheckedYet:
            break
        }
    }

    /// Called with the URL the NSOpenPanel returned. Persists the
    /// choice via `NotesDirectory.setConfiguredPath` so
    /// `RecordingCoordinator`'s note-writing path picks it up on the
    /// next transcribe — SPEC §9.1 default is used until then.
    func tapChooseNotesFolder(_ url: URL) {
        notesFolder = url
        NotesDirectory.setConfiguredPath(url)
    }

    /// User clicked Done. Idempotent.
    func tapFinish() {
        guard canFinish else { return }
        UserDefaults.standard.set(true, forKey: Self.onboardingCompletedKey)
    }

    // MARK: - Download

    private func startDownload() {
        downloadTask?.cancel()
        downloadGeneration &+= 1
        let generation = downloadGeneration
        speechModel = .downloadingModel(fraction: 0)

        // Same coalesce-progress-ticks pattern as RecordingCoordinator
        // uses for the Speech-model-needed popover state. One
        // AsyncStream buffers the newest fraction, one @MainActor
        // drain task writes state transitions monotonically.
        let (stream, continuation) = AsyncStream<Double>.makeStream(
            of: Double.self, bufferingPolicy: .bufferingNewest(1))

        let drain = Task { @MainActor [weak self] in
            var lastFraction: Double = 0
            for await fraction in stream {
                guard let self, self.downloadGeneration == generation,
                    case .downloadingModel = self.speechModel
                else { return }
                let clamped = max(lastFraction, min(1.0, fraction))
                lastFraction = clamped
                self.speechModel = .downloadingModel(fraction: clamped)
            }
        }

        downloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await self.speechModelInstance.downloadAndLoad(onProgress: { fraction in
                    continuation.yield(fraction)
                })
            } catch {
                continuation.finish()
                await drain.value
                if self.downloadGeneration == generation {
                    self.speechModel = .downloadPaused
                }
                return
            }
            continuation.finish()
            await drain.value
            if self.downloadGeneration == generation {
                self.speechModel = .allowed
            }
        }
    }

    // MARK: - Settings helpers

    private func openPrivacyPane(_ anchor: String) {
        let urlString =
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(anchor)"
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }
}
