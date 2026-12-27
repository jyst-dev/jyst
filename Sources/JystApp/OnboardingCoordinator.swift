// Drives the Getting Started window. Tracks the status of each of
// the three SPEC §10.10 rows (Microphone, Speech model, Save notes
// in), writes `onboardingCompleted` to UserDefaults when the user
// clicks Done, and polls permissions on window focus so a trip to
// System Settings is reflected without a relaunch.
//
// System Audio Recording is NOT a Getting Started row: macOS 14.2+
// exposes no public pre-query API for it, so an onboarding row
// can't honestly report its status without a real Core Audio Tap
// probe (which requires Lane B). The native prompt instead fires
// in context on the user's first Start-recording click. SPEC §10.10
// documents this; a dedicated row comes back when Lane B lands.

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

    /// Done is enabled when Microphone is allowed and the speech
    /// model is downloaded. System Audio Recording is prompted in
    /// context on the first Start-recording click (SPEC §10.10) —
    /// macOS has no public pre-query API, so it isn't a Getting
    /// Started row today. The save folder is purely optional.
    var canFinish: Bool {
        microphone == .allowed && speechModel == .allowed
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
        } else if let folder = try? NotesDirectory.defaultPath() {
            // `configuredPath` only throws if there is no user override
            // AND Documents resolution itself failed — rare, but on an
            // unusual Documents setup (iCloud "Desktop & Documents" on,
            // non-standard mount) a hand-built `~/Documents/Jyst` would
            // diverge from what `RecordingCoordinator` actually writes
            // to. Honor the same resolver here.
            self.notesFolder = folder
        } else {
            // Fallback of last resort: both resolvers threw. Keep the
            // row renderable; the user will reconfigure via Choose….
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
            // Safety net: whatever path we exit on — normal return,
            // thrown CancellationError from a FluidAudio cancellation
            // point, or any other error — the stream must close so
            // the drain Task completes and does not leak. The two
            // explicit `continuation.finish()` calls below drive the
            // ordering (finish → await drain.value → write terminal
            // state); `AsyncStream.Continuation.finish()` is
            // idempotent, so this defer is a pure belt-and-suspenders.
            defer { continuation.finish() }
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
