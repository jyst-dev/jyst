// Orchestrates one Lane A manual recording from the user's perspective:
// click Start → mic permission (if needed) → write PCM to disk → click
// Stop → finalize the session.json sidecar → transcribe (downloading
// the speech model first if needed) → write a Markdown note → Note
// saved. The audio pipeline lives in JystAudio; the filesystem layout
// and transcription pipeline live in JystCore / JystTranscription; this
// class is the SwiftUI-facing glue and the single source of truth for
// the popover and tray label.

import AppKit
import CoreAudio
import Foundation
import JystAppCore
import JystAudio
import JystCore
import JystTranscription
import Observation
import SwiftUI
import os.log

private let laneALogger = Logger(
    subsystem: "dev.jyst.Jyst",
    category: "RecordingCoordinator.LaneA"
)

private let laneBLogger = Logger(
    subsystem: "dev.jyst.Jyst",
    category: "RecordingCoordinator.LaneB"
)

@MainActor
@Observable
final class RecordingCoordinator {
    enum UIState: Sendable, Equatable {
        case idle
        case requestingPermission
        case permissionDenied
        case systemAudioRecordingDenied
        /// SPEC §10.5 prompt row — a supported call client
        /// (`bundleIdentifier`) is in an active call; the popover
        /// asks "Would you like to record this call?" with Record /
        /// Not now. Entered only from `.idle` so an in-flight
        /// recording is never interrupted.
        case callDetected(bundleIdentifier: String)
        case startingUp
        case recording(startedAt: Date, elapsed: TimeInterval, bundleIdentifier: String?)
        case stopping
        case speechModelNeeded(session: Session, approximateBytes: Int64)
        case downloadingModel(session: Session, progress: Double)
        case downloadPaused(session: Session)
        case transcribing(session: Session)
        case nothingRecorded
        case error(String)
    }

    private(set) var state: UIState = .idle {
        didSet {
            handleStateTransition(from: oldValue, to: state)
            continuePendingQuit()
        }
    }
    private(set) var showsDiscardConfirmation: Bool = false

    // MARK: - Quitting (SPEC §10.6)

    /// True from **Transcribe and quit** until Jyst quits or the quit
    /// is called off. The popover reads it for “Jyst will quit when
    /// the note is saved.”
    private(set) var isQuittingAfterNote: Bool = false
    /// True while the quit dialog is up. The silence auto-stop pauses
    /// meanwhile: the recording continues until the user chooses.
    private var isQuitDialogOpen: Bool = false
    /// When the user last chose **Keep recording**. Silence counts from
    /// here at the earliest, so quiet time behind the dialog cannot end
    /// the recording right after they asked to keep it.
    private var keptRecordingAt: Date?
    /// Set by `AppDelegate`; terminates the app.
    var onShouldQuit: (@MainActor () -> Void)?
    /// How long “Nothing recorded” stays up before a pending quit.
    private static let nothingRecordedNoticeDuration: Duration = .seconds(3)

    /// Tracks whether `StatusItemController` currently has the
    /// popover visible — toggled by `popoverDidAppear*` /
    /// `popoverDidDisappear`. Lets state transitions decide whether
    /// a fresh `.callDetected` entry should start the countdown
    /// immediately (popover already open via `settleAfterFlow`) or
    /// wait for the popover to appear.
    private var isPopoverVisible: Bool = false

    /// The most recent successful note that the user has not yet
    /// opened via the Notes menu item. `nil` after they click Notes,
    /// or when the previously-stored path no longer exists on disk.
    /// A new successful transcribe overwrites rather than accumulates
    /// — the dot points at the newest note, not a count.
    private(set) var latestUnreadNoteURL: URL?

    /// SPEC §6.4 per-lane signal health, rendered as the lane warning
    /// (§10.5). Updates on the ticker Task — same 500 ms cadence as
    /// the elapsed clock — from a `ChannelSignalMonitor` that the
    /// recorders feed via audio-callback-thread hooks. Reset to
    /// `.healthyBothLanes` on Start and after Stop so a stale warning
    /// never leaks into a fresh session's early frames.
    private(set) var laneHealth: ChannelSignalMonitor.State = .healthyBothLanes

    private var recorder: LaneARecording?
    private var systemAudioRecorder: LaneBRecording?
    private var signalMonitor: ChannelSignalMonitor?

    /// Factory for the Lane A recorder. Production = builds a
    /// `MicRecorder`; tests inject a canned-PCM fake.
    private let laneAFactory: @Sendable (URL, String?) -> LaneARecording
    /// Factory for the Lane B recorder. Production = builds a
    /// `SystemAudioRecorder`; tests inject a canned-PCM fake.
    private let laneBFactory: @Sendable (CallTargetDetector.Target, URL) -> LaneBRecording
    /// CoreAudio routing reader. Production = `.system`; tests inject
    /// a scripted route to drive SPEC §6.5's picker deterministically.
    private let routing: AudioRouting
    private var session: Session?
    private var tickerTask: Task<Void, Never>?
    private var transcribeTask: Task<Void, Never>?
    private let speechModel = SpeechModel()
    private let diarizationModel = DiarizationModel()

    /// Set to `true` when the user leaves the popover while the state
    /// is `.nothingRecorded` — the live-render (popover open through
    /// the stop+transcribe flow) or the first popover appearance was
    /// enough. The next popover appearance resets state to `.idle` so
    /// the row doesn't linger across sessions.
    private var nothingRecordedShown: Bool = false

    // MARK: - Call detection (SPEC §6.2 / §10.5)

    /// Live power-assertion monitor task, started in `init()` and
    /// cancelled when the coordinator deinits.
    private var callActivityTask: Task<Void, Never>?
    /// Carry-state owned by `CallDetectionReducer`. Holds the current
    /// active call instance (if any) and the set of call ids the user
    /// has clicked **Not now** on. Mirrors the reducer; every reducer
    /// transition returns the new value. The reducer, not this file,
    /// documents the lifecycle of each field.
    private var callDetection = CallDetectionReducer.State()
    /// The call-detection-relevant projection of `state`. Used as the
    /// facet input to every reducer method.
    private var callFacet: CallDetectionReducer.CurrentFacet {
        switch state {
        case .idle: return .idle
        case .callDetected(let bundleIdentifier):
            return .callDetected(bundleIdentifier: bundleIdentifier)
        default: return .busy
        }
    }

    /// Fires when the coordinator wants the menu-bar popover opened —
    /// wired by `AppDelegate` to `StatusItemController.showPopover()`.
    /// Called on every fresh entry to `.callDetected` (from any
    /// non-`.callDetected` state), so a user who has Zoom fullscreened
    /// sees the prompt without having to find the menu-bar item.
    /// Idempotent at the controller level: `showPopover()` is a no-op
    /// if the popover is already shown.
    ///
    /// Buffers a pending open through `didSet` for the launch-time
    /// race: the call-activity monitor starts inside `init` and can
    /// yield `.active` after `AppDelegate.applicationDidFinishLaunching`
    /// returns but before this callback is wired. Without the buffer,
    /// the first auto-open for a call already in progress at launch
    /// is dropped on the floor.
    var onShouldPresentPopover: (@MainActor () -> Void)? {
        didSet {
            if pendingPopoverOpen, let callback = onShouldPresentPopover {
                pendingPopoverOpen = false
                callback()
            }
        }
    }
    /// True when `shouldOpenPopover` fired before `onShouldPresentPopover`
    /// was wired. Consumed in `onShouldPresentPopover.didSet`.
    private var pendingPopoverOpen = false

    /// Set by `AppDelegate`. Closes the popover when the user clicks
    /// Start recording, when the Call detected prompt goes away
    /// without a recording, and when the "Settings…" row dispatches
    /// to the Settings window.
    /// The popover uses `.applicationDefined` behaviour (not
    /// `.transient`), so activating another window does not dismiss
    /// it — we close it here explicitly to keep the Settings window
    /// uncluttered.
    var onShouldDismissPopover: (@MainActor () -> Void)?

    /// Set by `AppDelegate` so the popover's "Settings…" row can
    /// open the Settings window. We route through a callback rather
    /// than SwiftUI's `Settings { }` scene because Jyst runs as
    /// `.accessory` (LSUIElement = YES); accessory apps have no
    /// visible main menu, so the `showSettingsWindow:` selector that
    /// the `Settings { }` scene installs there never reaches the
    /// responder chain and the shortcut silently no-ops.
    ///
    /// User-initiated only: the popover (the sole caller today)
    /// cannot appear before `applicationDidFinishLaunching` wires
    /// this callback, so no pending-open buffer is needed. If a
    /// future change auto-opens Settings — e.g. from a deep link or
    /// a `.callDetected` → Settings pivot — add a `pendingSettingsOpen`
    /// buffer parallel to `pendingPopoverOpen`.
    var onShouldPresentSettingsWindow: (@MainActor () -> Void)?

    /// Countdown shown in the Not-now row of the `.callDetected`
    /// popover (SPEC §10.5, Issue #39). Driven by `callDetectedTimer`
    /// and the `callDetectedTickerTask` below. Nil whenever the timer
    /// is not visibly ticking — including hover-paused — so the view
    /// can hide the text with `if let` and never render a stale value.
    private(set) var callDetectedCountdownSeconds: Int?
    /// Pure state machine for the countdown. The coordinator owns the
    /// ticker Task; the reducer owns the transition rules.
    private var callDetectedTimer: CallDetectedTimer.State = .idle
    /// Live tick Task — one `Task.sleep(1 s)` loop that fires
    /// `.tickOneSecond` into the reducer each second while
    /// `wantsTicker` is true. Cancelled on hover, close, dismiss,
    /// and expiry.
    private var callDetectedTickerTask: Task<Void, Never>?

    private static let latestUnreadNoteDefaultsKey = "dev.jyst.latestUnreadNoteURL"

    /// Reads the configured call-detected countdown through
    /// `SettingsStore` so we don't hand-roll the clamp twice. The
    /// store applies `SettingsStore.callDetectedTimeoutRange`.
    private func configuredCallDetectedTimeoutSeconds() -> Int {
        settings.callDetectedTimeoutSeconds
    }

    /// Lives alongside the coordinator so Settings-window writes show
    /// up on the next recording without a restart. SPEC §10.9 locks
    /// "a new microphone or silence setting applies from the next
    /// recording" — we read from this at `runStartFlow` / in the
    /// ticker, never mid-recording.
    let settings: SettingsStore

    init(
        laneAFactory: @escaping @Sendable (URL, String?) -> LaneARecording = { outputURL, uid in
            MicRecorder(outputURL: outputURL, preferredInputDeviceUID: uid)
        },
        laneBFactory: @escaping @Sendable (CallTargetDetector.Target, URL) -> LaneBRecording = {
            target, outputURL in
            SystemAudioRecorder(target: target, outputURL: outputURL)
        },
        routing: AudioRouting = .system,
        settings: SettingsStore = SettingsStore()
    ) {
        self.laneAFactory = laneAFactory
        self.laneBFactory = laneBFactory
        self.routing = routing
        self.settings = settings
        if let path = UserDefaults.standard.string(forKey: Self.latestUnreadNoteDefaultsKey),
            FileManager.default.fileExists(atPath: path)
        {
            self.latestUnreadNoteURL = URL(fileURLWithPath: path)
        } else {
            // Clean up a stale pointer so a moved/deleted note does
            // not leave an orphaned key sitting in UserDefaults.
            UserDefaults.standard.removeObject(forKey: Self.latestUnreadNoteDefaultsKey)
        }
        startCallActivityMonitor()
    }

    /// Starts the IOPM poll loop and routes every activity change
    /// through `handle(activity:)` on the main actor.
    ///
    /// No explicit `deinit` cancellation: the inner Task captures
    /// `[weak self]`, so when the coordinator deallocates the next
    /// yielded activity hits `guard let self else { return }` and
    /// the `for await` loop terminates. The stream's own
    /// `onTermination` then cancels the vendored poll task, so
    /// nothing is left running. Swift 6 strict concurrency blocks
    /// touching a `@MainActor` property from a nonisolated `deinit`
    /// anyway, which rules out the usual `cancel()`-on-deinit
    /// pattern without materially better safety.
    private func startCallActivityMonitor() {
        callActivityTask?.cancel()
        callActivityTask = Task { [weak self] in
            for await activity in CallActivityMonitor.liveStream() {
                guard let self else { return }
                self.handle(activity: activity)
            }
        }
    }

    /// State-machine edge for a monitor transition. Delegates to the
    /// pure `CallDetectionReducer`; this method is the UIState-side
    /// adapter. SPEC §10.5: only `.idle ↔ .callDetected` edges are
    /// driven; an in-flight recording or transcribe is never
    /// interrupted by the monitor.
    private func handle(activity: CallActivityMonitor.CallActivity) {
        apply(
            CallDetectionReducer.apply(
                activity: activity, facet: callFacet, state: callDetection))
    }

    /// User clicked **Not now** on `.callDetected`. Dismiss the
    /// prompt for this specific call only — if the call ends and a
    /// new one begins (new `callID`), the prompt returns.
    func dismissDetectedCall() {
        apply(
            CallDetectionReducer.dismissingDetectedCall(
                facet: callFacet, state: callDetection))
    }

    /// Adds the currently-active call's id to the dismissal set, so
    /// after the user records that call and clicks Stop,
    /// `settleAfterFlow` falls through to `.idle` instead of
    /// immediately re-prompting "Zoom call detected" for the meeting
    /// they are already finishing. A manual Start with no active
    /// call is a no-op.
    private func dismissActiveCallForThisSession() {
        callDetection = CallDetectionReducer.startingManually(state: callDetection)
    }

    /// Returns to the resting UI state at the end of a user flow
    /// (stop, transcribe, discard, dismiss-error). If a supported
    /// call is still active and the user has not already dismissed
    /// it, re-enters `.callDetected` so they can start a fresh
    /// recording for the ongoing call — the stream already yielded
    /// that call's `.active` edge while the user was busy
    /// recording, so it will not yield again, and a plain
    /// `state = .idle` here would hide an active-and-undismissed
    /// call behind the Idle row forever (§10.5 "A new recording
    /// always takes priority" explicitly reads the other direction;
    /// SPEC does not say to drop the prompt for the next call).
    private func settleAfterFlow() {
        // A pending quit must not turn into a prompt or an automatic
        // recording for whichever call is active now.
        if isQuittingAfterNote {
            state = .idle
            return
        }
        apply(CallDetectionReducer.settleAfterFlow(state: callDetection))
    }

    /// Applies a reducer `Transition` back to the coordinator —
    /// updates carry-state, flips UIState per the facet change, and
    /// fires the popover open/close callbacks when asked.
    private func apply(_ transition: CallDetectionReducer.Transition) {
        callDetection = transition.newState
        switch transition.facetChange {
        case .none:
            break
        case .toIdle:
            state = .idle
        case .toCallDetected(let bundleIdentifier):
            // SPEC §10.9: "Start recording automatically when a call
            // is detected" skips the `.callDetected` prompt entirely
            // and jumps straight into the start flow. We still let
            // the popover open so the user sees recording status —
            // they just don't have to click Start.
            if settings.startAutomaticallyOnCall {
                dismissActiveCallForThisSession()
                state = .requestingPermission
                Task { await runStartFlow(detectedBundleID: bundleIdentifier) }
            } else {
                state = .callDetected(bundleIdentifier: bundleIdentifier)
            }
        }
        if transition.shouldOpenPopover {
            if let callback = onShouldPresentPopover {
                callback()
            } else {
                pendingPopoverOpen = true
            }
        }
        if transition.shouldClosePopover {
            // The prompt is gone, so an open that is still waiting for
            // its callback must not surface the Idle menu.
            pendingPopoverOpen = false
            onShouldDismissPopover?()
        }
    }

    /// User clicked the primary action button. State transitions
    /// happen synchronously so a second rapid click lands on the
    /// in-progress state and is ignored.
    func tapPrimary() {
        switch state {
        case .idle, .nothingRecorded:
            dismissActiveCallForThisSession()
            state = .requestingPermission
            onShouldDismissPopover?()
            Task { [bundleID = callDetection.activeCallInstance?.bundleIdentifier] in
                await runStartFlow(detectedBundleID: bundleID)
            }
        case .callDetected:
            // Primary button on the prompt row is **Record** —
            // same flow as manual Start, only the UI entry point
            // differs. Snapshot the bundle id *now* so that an
            // `.active → .none` transition during the async
            // permission/start handshake can't blank out the
            // "Recording Zoom"/"Recording Teams" header.
            dismissActiveCallForThisSession()
            state = .requestingPermission
            onShouldDismissPopover?()
            Task { [bundleID = callDetection.activeCallInstance?.bundleIdentifier] in
                await runStartFlow(detectedBundleID: bundleID)
            }
        case .permissionDenied, .systemAudioRecordingDenied:
            dismissActiveCallForThisSession()
            state = .requestingPermission
            Task { [bundleID = callDetection.activeCallInstance?.bundleIdentifier] in
                await runStartFlow(detectedBundleID: bundleID)
            }
        case .recording:
            state = .stopping
            Task { await runStopFlow() }
        case .error:
            settleAfterFlow()
        case .requestingPermission, .startingUp, .stopping,
            .speechModelNeeded, .downloadingModel, .downloadPaused,
            .transcribing:
            break
        }
    }

    /// Called from `StatusItemController` via `NSPopoverDelegate`
    /// when the popover becomes visible. Four concerns:
    ///   1. Flip `isPopoverVisible` so state transitions know whether
    ///      a fresh `.callDetected` entry should start the countdown
    ///      now or wait for the next appear.
    ///   2. If we're parked in `.permissionDenied` but the user has
    ///      flipped the Microphone toggle in System Settings while we
    ///      were hidden, drop back to Idle so the Start button is
    ///      reachable without a relaunch.
    ///      `.systemAudioRecordingDenied` is kept STICKY — there is
    ///      no pre-query API for SAR, so bouncing back to Idle would
    ///      silently hide the "Open System Settings" button.
    ///   3. The "Nothing recorded" row is sticky — once the user has
    ///      left the popover with it visible (`popoverDidDisappear`
    ///      sets `nothingRecordedShown`), the next appearance resets
    ///      to Idle so the row does not linger.
    ///   4. If the appearance lands us on `.callDetected`, start a
    ///      fresh timer (SPEC §10.5 / Issue #39). Re-opening a
    ///      previously-closed prompt restarts at the full total.
    func popoverDidAppear() {
        isPopoverVisible = true

        if case .permissionDenied = state, MicPermission.current() == .authorized {
            settleAfterFlow()
        }
        if case .nothingRecorded = state, nothingRecordedShown {
            settleAfterFlow()
        }

        if case .callDetected = state {
            applyCallDetectedTimerEvent(
                .startFresh(totalSeconds: configuredCallDetectedTimeoutSeconds()))
        }
    }

    /// Called from `StatusItemController` via `NSPopoverDelegate` on
    /// every popover close. SPEC §10.5 (Issue #39): closing the
    /// popover does NOT count as Not-now; the call stays
    /// `.callDetected` and the countdown is cancelled so a background
    /// popover can never silently dismiss the call. Also records
    /// `.nothingRecorded` as seen so the next appearance resets Idle.
    func popoverDidDisappear() {
        isPopoverVisible = false
        if case .nothingRecorded = state {
            nothingRecordedShown = true
        }
        applyCallDetectedTimerEvent(.cancel)
    }

    /// State-transition hook (fires from `state.didSet` on every
    /// mutation). Starts the countdown when a fresh `.callDetected`
    /// appears while the popover is already visible (the
    /// `settleAfterFlow` path doesn't re-enter through `.onAppear`),
    /// and cancels it whenever we leave `.callDetected` by any path
    /// (Record → `.requestingPermission`, monitor → `.idle`, etc.).
    private func handleStateTransition(from old: UIState, to new: UIState) {
        let oldBundle: String?
        if case .callDetected(let bundle) = old { oldBundle = bundle } else { oldBundle = nil }
        let newBundle: String?
        if case .callDetected(let bundle) = new { newBundle = bundle } else { newBundle = nil }

        switch (oldBundle, newBundle) {
        case (.some, .none):
            applyCallDetectedTimerEvent(.cancel)
        case (.none, .some):
            if isPopoverVisible {
                applyCallDetectedTimerEvent(
                    .startFresh(totalSeconds: configuredCallDetectedTimeoutSeconds()))
            }
        case (.some(let oldID), .some(let newID)) where oldID != newID:
            // Direct call switch (e.g. Zoom → Teams while the popover
            // is open on the old prompt). Treat as a brand-new prompt
            // so the countdown restarts from the configured full
            // timeout instead of inheriting the outgoing call's
            // remaining seconds — otherwise the new prompt could
            // auto-dismiss within a handful of seconds.
            if isPopoverVisible {
                applyCallDetectedTimerEvent(
                    .startFresh(totalSeconds: configuredCallDetectedTimeoutSeconds()))
            }
        default:
            break
        }
    }

    /// SwiftUI `.onHover` entry point for the `.callDetected` subtree.
    /// `entered == true` → pause; `entered == false` → resume. No-op
    /// on any other state (hover on an Idle popover doesn't matter).
    func callDetectedHoverChanged(entered: Bool) {
        guard case .callDetected = state else { return }
        applyCallDetectedTimerEvent(entered ? .hoverEntered : .hoverExited)
    }

    /// Single entry point for every timer event — folds through the
    /// reducer, publishes the new `visibleSeconds`, adjusts the
    /// ticker Task to match `wantsTicker`, and fires `dismissDetectedCall`
    /// exactly once on the `.running → .expired` rising edge.
    private func applyCallDetectedTimerEvent(_ event: CallDetectedTimer.Event) {
        let prior = callDetectedTimer
        callDetectedTimer = CallDetectedTimer.apply(event: event, to: prior)
        callDetectedCountdownSeconds = CallDetectedTimer.visibleSeconds(in: callDetectedTimer)

        let wants = CallDetectedTimer.wantsTicker(in: callDetectedTimer)
        if wants && callDetectedTickerTask == nil {
            spawnCallDetectedTickerTask()
        } else if !wants {
            callDetectedTickerTask?.cancel()
            callDetectedTickerTask = nil
        }

        // Rising edge only — many spurious ticks on `.expired` must
        // not re-fire the dismissal.
        if CallDetectedTimer.isExpired(callDetectedTimer) && !CallDetectedTimer.isExpired(prior) {
            dismissDetectedCall()
        }
    }

    /// Spawns the 1 Hz tick loop. Lives for as long as the reducer
    /// says `wantsTicker`; the loop itself exits as soon as the task
    /// is cancelled (which this file does from
    /// `applyCallDetectedTimerEvent` on hover/cancel/expiry).
    private func spawnCallDetectedTickerTask() {
        callDetectedTickerTask?.cancel()
        callDetectedTickerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                guard let self else { return }
                self.applyCallDetectedTimerEvent(.tickOneSecond)
            }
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

    func openSystemAudioRecordingSettings() {
        // macOS 14.2+ anchor for the System Audio Recording pane in
        // System Settings → Privacy & Security. The anchor name was
        // added with the Core Audio Tap API in Sonoma 14.2; we
        // require that version for the recorder anyway (SPEC §4).
        guard
            let url = URL(
                string:
                    "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AudioCapture"
            )
        else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    /// Settings "Check now" probe for System Audio Recording.
    ///
    /// macOS has no pre-query TCC API for SAR, so the only way to
    /// learn the current grant is to attempt a tap. We briefly open a
    /// self-tap (tap target == our own PID, no output audio needed)
    /// and inspect the outcome:
    ///
    ///   - start() succeeds → `.allowed`, persisted and reflected in
    ///     the Settings badge.
    ///   - start() throws `systemAudioRecordingDenied` → `.denied`,
    ///     persisted.
    ///   - any other error → return nil, do not clobber the persisted
    ///     state, so a transient HAL glitch (e.g. the output device
    ///     changed mid-probe) does not downgrade a previously-known
    ///     good status.
    ///
    /// Runs the actual `SystemAudioRecorder.start()` on a detached
    /// task because tap creation touches CoreAudio and should not
    /// stall the Settings window's run loop. Writes `settings
    /// .lastKnownSARStatus` on the main actor on return.
    @discardableResult
    func probeSystemAudioPermission() async -> PermissionDiagnostics.SARLastOutcome? {
        let probeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("jyst-sar-probe-\(UUID().uuidString).pcm")
        let outcome = await Task.detached(priority: .userInitiated) {
            () -> PermissionDiagnostics.SARLastOutcome? in
            let recorder = SystemAudioRecorder(targetPID: getpid(), outputURL: probeURL)
            do {
                try recorder.start()
                recorder.stop()
                try? FileManager.default.removeItem(at: probeURL)
                return .allowed
            } catch SystemAudioRecorder.Error.systemAudioRecordingDenied {
                try? FileManager.default.removeItem(at: probeURL)
                return .denied
            } catch {
                try? FileManager.default.removeItem(at: probeURL)
                return nil
            }
        }.value
        if let outcome {
            settings.lastKnownSARStatus = outcome
        }
        return outcome
    }

    func dismissError() {
        transcribeTask?.cancel()
        transcribeTask = nil
        settleAfterFlow()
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
        settleAfterFlow()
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
        settleAfterFlow()
    }

    func dismissDiscardConfirmation() {
        showsDiscardConfirmation = false
    }

    // MARK: - Quit actions (SPEC §10.6)

    func quitDialogWillOpen() {
        isQuitDialogOpen = true
    }

    func quitDialogDidClose() {
        isQuitDialogOpen = false
        keptRecordingAt = Date()
    }

    /// User chose **Transcribe and quit**. Stops like the Stop button;
    /// `continuePendingQuit` quits once the note is saved.
    func transcribeThenQuit() {
        isQuittingAfterNote = true
        if case .recording = state {
            tapPrimary()
        } else {
            // The recording ended while the dialog was closing.
            continuePendingQuit()
        }
    }

    /// User chose **Quit without transcribing**. Deletes only the
    /// recording in progress. Returns false when the audio could not
    /// be deleted: the dialog promised it would be, so Jyst stays open
    /// and says so.
    func discardRecordingInProgress() -> Bool {
        guard case .recording = state, let session else { return true }
        tickerTask?.cancel()
        tickerTask = nil
        systemAudioRecorder?.stop()
        // A failed stop only means the file was not closed cleanly,
        // which does not matter for a file about to be deleted.
        _ = try? recorder?.stop()
        self.session = nil
        recorder = nil
        systemAudioRecorder = nil
        signalMonitor = nil
        laneHealth = .healthyBothLanes
        do {
            try FileManager.default.removeItem(at: session.directory)
        } catch {
            state = .error(
                "The recording could not be deleted. \(error.localizedDescription)")
            return false
        }
        state = .idle
        return true
    }

    /// Runs after every state change while a quit is pending. Quitting
    /// hops through a Task so the app never terminates from inside
    /// `state.didSet`.
    private func continuePendingQuit() {
        guard isQuittingAfterNote else { return }
        switch QuitFlow.step(after: quitProgress) {
        case .wait:
            break
        case .quit:
            Task { onShouldQuit?() }
        case .quitAfterNotice:
            onShouldPresentPopover?()
            Task {
                try? await Task.sleep(for: Self.nothingRecordedNoticeDuration)
                guard isQuittingAfterNote, case .nothingRecorded = state else { return }
                onShouldQuit?()
            }
        case .stayOpen(let showPopover):
            isQuittingAfterNote = false
            if showPopover { onShouldPresentPopover?() }
        }
    }

    private var quitProgress: QuitFlow.Progress {
        switch state {
        case .stopping, .transcribing: return .working
        case .idle: return .finished
        case .nothingRecorded: return .nothingRecorded
        case .speechModelNeeded, .downloadingModel, .downloadPaused: return .waitingForModel
        case .error: return .failed
        case .callDetected, .requestingPermission, .permissionDenied,
            .systemAudioRecordingDenied, .startingUp, .recording:
            return .superseded
        }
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

    /// `detectedBundleID` is the bundle id of the call client that
    /// was active at the moment the user clicked Record (or nil for
    /// a manual start with no detected call). It is snapshotted by
    /// `tapPrimary` *before* the permission + start handshake, so a
    /// transient `.active → .none` monitor edge during the async
    /// handshake cannot blank out the "Recording Zoom"/"Recording
    /// Teams" header mid-flow.
    private func runStartFlow(detectedBundleID: String? = nil) async {
        let current = MicPermission.current()
        let permission: MicPermission =
            current == .authorized ? current : await MicPermission.request()
        guard permission == .authorized else {
            failStart(.permissionDenied)
            return
        }

        state = .startingUp
        var createdSession: Session?
        do {
            let store = try SessionStore(root: try SessionStore.defaultRoot())
            let newSession = try store.createSession()
            createdSession = newSession

            // SPEC §6.5 — pick the mic device before building the recorder.
            // Nil UID = follow the system default (unchanged behavior from
            // pre-Phase-2d). A resolved override is only used when the
            // picker says `.preferredBuiltInForBluetoothHeadset`.
            let preferredUID = resolvePreferredInputDeviceUID()

            let newRecorder = laneAFactory(
                store.laneAURL(for: newSession),
                preferredUID
            )

            // Lane B is best-effort. Peek at the detector *before*
            // creating recorders so the signal monitor knows whether
            // Lane B is in scope for this session. A later tap failure
            // (SAR denied, process gone) will keep the monitor's Lane B
            // marked applicable; it just stays silent and the §10.5 row
            // amber-warns per the usual path.
            let detectedTarget = CallTargetDetector.current()
            let monitor = ChannelSignalMonitor(
                laneBApplicable: detectedTarget != nil,
                startedAt: newSession.startedAt
            )
            newRecorder.onInputBuffer = { [weak monitor] samples in
                monitor?.pushLaneA(samples: samples)
            }
            try newRecorder.start()
            // Lane B begins here too, however long it takes to start or the
            // call app takes to play something (SPEC §6.1).
            let recordingStart = AudioGetCurrentHostTime()

            var laneBRecorder: LaneBRecording?
            if let target = detectedTarget {
                let targetPID = target.processIdentifier
                let bundleID = target.bundleIdentifier
                let candidate = laneBFactory(target, store.laneBURL(for: newSession))
                // Wire give-up callbacks + signal monitor before
                // start() so same-tick first-buffer events are
                // observed.
                candidate.onGiveUp = {
                    laneBLogger.error(
                        "Lane B capture abandoned: restart budget exhausted (pid=\(targetPID, privacy: .public), bundle=\(bundleID, privacy: .public))"
                    )
                }
                candidate.onSilentTrackWatchdogGaveUp = {
                    laneBLogger.error(
                        "Lane B silent-track watchdog gave up (pid=\(targetPID, privacy: .public), bundle=\(bundleID, privacy: .public))"
                    )
                }
                candidate.recordingStart = recordingStart
                candidate.liveSink = { [weak monitor] buffer in
                    buffer.samples.withUnsafeBufferPointer { ptr in
                        monitor?.pushLaneB(samples: ptr)
                    }
                }
                do {
                    try candidate.start()
                    laneBRecorder = candidate
                    // Persist the positive SAR outcome so Settings'
                    // Permissions row can render "Allowed" without
                    // waiting for another recording attempt. SAR has
                    // no pre-query TCC API; this is our only signal.
                    settings.lastKnownSARStatus = .allowed
                } catch SystemAudioRecorder.Error.systemAudioRecordingDenied {
                    laneBLogger.error(
                        "Lane B start: System Audio Recording denied (pid=\(targetPID, privacy: .public), bundle=\(bundleID, privacy: .public)); rolling back session"
                    )
                    _ = try? newRecorder.stop()
                    try? FileManager.default.removeItem(at: newSession.directory)
                    settings.lastKnownSARStatus = .denied
                    failStart(.systemAudioRecordingDenied)
                    return
                } catch {
                    laneBLogger.error(
                        "Lane B start failed (non-denied), falling back to Lane A only: \(String(describing: error), privacy: .public)"
                    )
                }
            }

            session = newSession
            recorder = newRecorder
            systemAudioRecorder = laneBRecorder
            signalMonitor = monitor
            // Seed from the monitor so Lane B's `.notApplicable` is
            // reflected from the first render — a hard `.healthyBothLanes`
            // would flash an "Others" row for Lane-A-only sessions until
            // the first ticker tick overwrote it.
            laneHealth = monitor.state(at: newSession.startedAt)
            let startedAt = newSession.startedAt
            // Carry the detected bundle id into the Recording state
            // so SPEC §10.5's "Recording Zoom" / "Recording Teams"
            // header has the client name without a second lookup.
            // Use the bundle id snapshotted by tapPrimary, not a
            // fresh read of `activeCallInstance` — the monitor may
            // have emitted `.none` during this async flow. Still
            // nil out the header for a no-Lane-B recording: if
            // SystemAudioRecorder failed to start, the label would
            // mislead the user about what's being recorded.
            let bundleID = laneBRecorder != nil ? detectedBundleID : nil
            state = .recording(
                startedAt: startedAt,
                elapsed: 0,
                bundleIdentifier: bundleID
            )
            startTicker(from: startedAt, bundleIdentifier: bundleID)
        } catch {
            if let createdSession {
                try? FileManager.default.removeItem(at: createdSession.directory)
            }
            failStart(.error(error.localizedDescription))
        }
    }

    /// Shows why a recording could not start. Start recording closes
    /// the popover (SPEC §10.5), so a failure has to bring it back or
    /// the user would believe the call is being recorded.
    private func failStart(_ failure: UIState) {
        state = failure
        onShouldPresentPopover?()
    }

    private func runStopFlow() async {
        tickerTask?.cancel()
        tickerTask = nil

        guard let runningSession = session, let runningRecorder = recorder else {
            settleAfterFlow()
            return
        }
        let runningLaneB = systemAudioRecorder
        session = nil
        recorder = nil
        systemAudioRecorder = nil
        signalMonitor = nil
        laneHealth = .healthyBothLanes

        let finished: Session
        do {
            // Stop Lane B first — idempotent and non-throwing, so
            // we release its file handle even if MicRecorder.stop()
            // throws and we exit via `.error` below.
            runningLaneB?.stop()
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
                ),
                laneB: Self.laneBMetadata(for: runningLaneB)
            )
            try store.writeMetadata(metadata, for: finished)
        } catch {
            state = .error(error.localizedDescription)
            return
        }

        if SpeechModel.isDownloaded() && DiarizationModel.isDownloaded() {
            state = .transcribing(session: finished)
            transcribeTask = Task { await runTranscribe(session: finished) }
        } else {
            state = .speechModelNeeded(
                session: finished,
                approximateBytes: Self.combinedModelDownloadBytes
            )
        }
    }

    /// Combined approximate download size for both the Parakeet ASR
    /// bundle and the offline Sortformer diarizer bundle. SPEC §10.7's
    /// "Speech models needed" state shows this single figure because
    /// the two downloads happen under one gesture.
    static let combinedModelDownloadBytes: Int64 =
        SpeechModel.approximateDownloadBytes + DiarizationModel.approximateDownloadBytes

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

        // Download the two models sequentially under a single
        // progress bar. ASR gets the first ~86 % of the bar (its
        // bundle is ~6× the diarizer's), the diarizer takes the
        // remaining ~14 %. The split roughly matches on-disk sizes
        // so the bar's speed stays visually consistent.
        let asrFraction =
            Double(SpeechModel.approximateDownloadBytes)
            / Double(Self.combinedModelDownloadBytes)
        do {
            _ = try await speechModel.downloadAndLoad(
                onProgress: { fraction in
                    continuation.yield(fraction * asrFraction)
                })
            // When ASR was already cached on disk, downloadAndLoad
            // returns without firing any progress callback, so the
            // bar would sit at 0 % through the entire ASR phase and
            // then jump to the handoff point when the diarizer
            // starts. Explicitly snap to `asrFraction` so the bar
            // reflects the completed ASR half before the diarizer
            // takes over the remaining fraction.
            continuation.yield(asrFraction)
            try await diarizationModel.downloadAndLoad(
                onProgress: { fraction in
                    continuation.yield(asrFraction + fraction * (1.0 - asrFraction))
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
        let laneBURL = session.directory.appendingPathComponent(
            "laneB.pcm", isDirectory: false
        )
        let hasLaneB = FileManager.default.fileExists(atPath: laneBURL.path)
        let transcriber = Transcriber(model: speechModel, diarizationModel: diarizationModel)

        let transcript: Transcript
        do {
            let laneA = try await transcriber.transcribeLaneA(pcmFile: laneAURL)
            if hasLaneB {
                // Lane B transcription is best-effort, matching the
                // best-effort capture in runStartFlow — a failure
                // here must not cost the user their You-only note.
                // `cacheMissing` is the one exception: it means the
                // whole model vanished, which also sinks Lane A on
                // a second attempt, so let it propagate.
                do {
                    let laneB = try await transcriber.transcribeLaneB(pcmFile: laneBURL)
                    transcript = Transcript.merged([laneA, laneB])
                } catch SpeechModel.Error.cacheMissing {
                    throw SpeechModel.Error.cacheMissing
                } catch DiarizationModel.Error.cacheMissing {
                    // Sortformer bundle went missing mid-session (user
                    // cleared the cache, OS evicted). Same handling as
                    // Lane A cacheMissing: propagate so the outer
                    // catch returns to .speechModelNeeded and the user
                    // can re-download both bundles together.
                    throw DiarizationModel.Error.cacheMissing
                } catch let error as CancellationError {
                    throw error
                } catch {
                    laneBLogger.error(
                        "Lane B transcription failed, keeping Lane A only: \(String(describing: error), privacy: .public)"
                    )
                    transcript = laneA
                }
            } else {
                transcript = laneA
            }
        } catch is CancellationError {
            return  // state was already updated by confirmDiscardRecording
        } catch SpeechModel.Error.cacheMissing, DiarizationModel.Error.cacheMissing {
            // Rare race: either model's cache went away between
            // isDownloaded() and the transcribe/diarize call. Fall
            // back to the Download prompt — it re-downloads both
            // bundles together (whichever one is missing), matching
            // the single-gesture UI in SPEC §10.7.
            state = .speechModelNeeded(
                session: session,
                approximateBytes: Self.combinedModelDownloadBytes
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
        settleAfterFlow()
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

    /// Build the Lane B `LaneAudio` row from the recorder and its
    /// output file on disk. `SystemAudioRecorder.stop()` doesn't
    /// return a byte count (the vendored IOProc writes directly to
    /// the fd and we don't tap the write path), so sidecar metadata
    /// reads the final file size — correct because the vendored
    /// `stop()` drains the write queue before returning.
    ///
    /// Returns nil when the recorder is nil (no Lane B this session)
    /// or when the file-size read fails (sandbox denial, file
    /// removed between stop and metadata write). An unreadable file
    /// is logged rather than silently normalized to `bytes_written:
    /// 0`, which downstream tooling could misread as "Lane B ran
    /// but captured nothing."
    private static func laneBMetadata(for recorder: LaneBRecording?)
        -> SessionMetadata.LaneAudio?
    {
        guard let recorder else { return nil }
        let bytes: Int
        do {
            let attrs = try FileManager.default.attributesOfItem(
                atPath: recorder.outputURL.path)
            guard let size = attrs[.size] as? Int else {
                laneBLogger.error(
                    "Lane B stop: file-size attribute missing or wrong type at \(recorder.outputURL.path, privacy: .public); omitting lane_b from sidecar"
                )
                return nil
            }
            bytes = size
        } catch {
            laneBLogger.error(
                "Lane B stop: failed to read output file size at \(recorder.outputURL.path, privacy: .public): \(String(describing: error), privacy: .public); omitting lane_b from sidecar"
            )
            return nil
        }
        return SessionMetadata.LaneAudio(
            path: "laneB.pcm",
            sampleRate: SystemAudioRecorder.sampleRate,
            channels: SystemAudioRecorder.channels,
            bitDepth: SystemAudioRecorder.bitDepth,
            byteOrder: .littleEndian,
            encoding: .pcmFloat,
            bytesWritten: bytes
        )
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

    private func startTicker(from startedAt: Date, bundleIdentifier: String?) {
        tickerTask?.cancel()
        // Snapshot the auto-stop threshold at session start, per
        // SPEC §10.9: "a new … silence setting applies from the next
        // recording." A mid-recording change in Settings does not
        // retroactively shorten/lengthen the current session.
        let autoStopSeconds = TimeInterval(settings.stopAfterSilenceSeconds)
        keptRecordingAt = nil
        tickerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, case .recording = self.state else { return }
                    let now = Date()
                    self.state = .recording(
                        startedAt: startedAt,
                        elapsed: now.timeIntervalSince(startedAt),
                        bundleIdentifier: bundleIdentifier
                    )
                    if let monitor = self.signalMonitor {
                        let next = monitor.state(at: now)
                        if next != self.laneHealth {
                            self.laneHealth = next
                        }
                        // SPEC §6.3 dual auto-stop: end the session when
                        // both lanes have been silent for the configured
                        // window. `timeSinceLastSignalEitherLane` falls
                        // back to session-start when neither lane has
                        // ever delivered signal, so a muted-mic session
                        // doesn't record forever either.
                        let silence = min(
                            monitor.timeSinceLastSignalEitherLane(at: now),
                            self.keptRecordingAt.map(now.timeIntervalSince) ?? .infinity)
                        if !self.isQuitDialogOpen, silence >= autoStopSeconds {
                            // Cancel the ticker in-line before
                            // spawning the stop task so a subsequent
                            // tick can never schedule a second
                            // runStopFlow before the first one
                            // nils out `signalMonitor`.
                            self.tickerTask?.cancel()
                            self.tickerTask = nil
                            self.state = .stopping
                            Task { await self.runStopFlow() }
                            return
                        }
                    }
                }
            }
        }
    }

    /// Reads the current CoreAudio route, runs SPEC §6.5's picker, logs
    /// the decision, and returns the UID to pin (nil = follow system
    /// default). Returns `nil` on a route-read failure as well — the
    /// recorder then follows the system default and we log at warning
    /// rather than blocking Start.
    ///
    /// If the user has picked a specific mic in Settings and that UID
    /// is still present in the current input list, that choice wins
    /// over the automatic SPEC §6.5 picker. The explicit user choice
    /// is surfaced in the picker row itself ("Jyst uses the Mac's
    /// built-in microphone with AirPods…" is a doc note, not an
    /// override — the user gets what they asked for).
    private func resolvePreferredInputDeviceUID() -> String? {
        let selection: MicDeviceSelection.Selection
        do {
            let defaultInputID = try routing.defaultInputDevice()
            let defaultInput = try routing.describe(defaultInputID, 1)
            let defaultOutput: AudioRouteDetection.Device? =
                (try? routing.defaultOutputDevice()).flatMap {
                    try? routing.describe($0, 0)
                }
            let availableInputs = (try? routing.allInputDevices()) ?? [defaultInput]
            if let chosenUID = settings.micDeviceUID,
                availableInputs.contains(where: { $0.uid == chosenUID })
            {
                laneALogger.info(
                    "Lane A: honouring Settings-chosen mic (uid=\(chosenUID, privacy: .public))"
                )
                return chosenUID
            }
            selection = MicDeviceSelection.select(
                defaultInput: defaultInput,
                defaultOutput: defaultOutput,
                availableInputs: availableInputs
            )
        } catch {
            laneALogger.warning(
                "SPEC §6.5 picker skipped (route read failed): \(String(describing: error), privacy: .public)"
            )
            return nil
        }

        switch selection.reason {
        case .preferredBuiltInForBluetoothHeadset:
            laneALogger.info(
                "Lane A: avoiding BT headset input; recording from \(selection.selectedInput.name, privacy: .public) (uid=\(selection.selectedInput.uid, privacy: .public))"
            )
            return selection.selectedInput.uid
        case .noBuiltInFallbackAvailable:
            laneALogger.error(
                "Lane A: BT headset is the only input (headless Mac?) — recording from \(selection.selectedInput.name, privacy: .public); audio will be HFP quality"
            )
            return nil
        case .defaultIsSafe:
            return nil
        }
    }
}
