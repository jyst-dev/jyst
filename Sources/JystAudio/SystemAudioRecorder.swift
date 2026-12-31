// Lane B capture — Core Audio Tap against a specific target process.
//
// Thin facade over the vendored `AudioTapLib.AppAudioCapture`
// (`Packages/AudioTap/`, SPEC §5, §14.2). The vendored package owns
// the hard parts: PID translation, aggregate device creation,
// resample + downmix to 16 kHz mono on the IOProc thread, silent-
// track watchdog, output-device-change restart, Chromium helper
// quirks. This file adds the two pieces Jyst actually cares about:
//
//   1. An API surface that matches `MicRecorder`'s shape so the
//      recording coordinator (future PR) can start / stop both
//      lanes with one mental model.
//   2. A typed TCC-denied error so the Getting Started row + the
//      Settings surface (future PRs) can map it to SPEC §10.10's
//      denied-state UX without parsing CoreAudio OSStatus codes.
//
// The output file carries headerless **Float32 LE** PCM at 16 kHz
// mono, because that is what the vendored resampler emits. Lane A
// still writes Int16 LE; the two formats will converge in a later
// PR. For now `PCMLoader.loadFloat32LE` (sibling of
// `loadInt16LE`) reads what Lane B writes, and
// `JystTranscription.Transcriber.transcribeLaneB(pcmFile:)` wires it
// through the ASR with the `Speaker 1` default label (full
// `Speaker 1..N` diarization comes in the Sortformer PR).

import AudioTapLib
import Foundation

/// Spools 16 kHz mono Float32 LE PCM from a target process to disk
/// via Core Audio Taps. See the file header for the lane-B rationale.
@available(macOS 14.2, *)
public final class SystemAudioRecorder: LaneBRecording, @unchecked Sendable {
    public enum Error: Swift.Error, Equatable {
        /// `AudioHardwareCreateProcessTap` failed with a status that
        /// maps to a denied System Audio Recording TCC grant.
        /// Distinguished from other HAL failures so the UI layer can
        /// show the SPEC §10.10 denied-state treatment without
        /// parsing the raw OSStatus itself.
        case systemAudioRecordingDenied
        /// A different HAL or configuration failure. `message` carries
        /// the underlying description for log/crash reports.
        case tapCreateFailed(message: String)
        /// The output file could not be created with the required
        /// `0600` permission (SPEC §12 "audio files use 0600").
        case outputFileNotCreatable(path: String, message: String)
        /// The underlying `AppAudioCapture` abandoned the recording
        /// because its restart budget ran out or an attempt exceeded
        /// its deadline. Surfaced through the capture lifecycle;
        /// callers that need to react observe `onGiveUp`.
        case captureGaveUp
        /// The process-tree enumeration found no PIDs under the
        /// target bundle. Either the app exited between detection
        /// and `start()`, or its running PIDs live outside the
        /// bundle root (not expected for a normal `.app` install).
        case noProcessesToTap
    }

    /// On-disk format constants, mirrored from the vendored
    /// `AppAudioCapture` resampler output. Exposed as `static let`
    /// so the recording coordinator's sidecar-metadata writer reads
    /// them from here rather than hardcoding — same source-of-truth
    /// shape `MicRecorder.sampleRate` / `.channels` / `.bitDepth`
    /// use for Lane A. Change these together with the vendored
    /// output format (see file header).
    public static let sampleRate: Int = 16_000
    public static let channels: Int = 1
    public static let bitDepth: Int = 32

    /// The primary pid the recorder was constructed with. Kept for
    /// log breadcrumbs and for the test harness to assert against.
    ///
    /// Important: when the recorder was built with `init(target:)`,
    /// the installed tap does NOT necessarily cover this exact pid.
    /// `start()` resolves the full process tree under the target's
    /// bundle and may filter out Chromium shell/helper pids that
    /// do not carry audio — Teams 2.x, for example, routes call
    /// audio through a utility helper under the Teams bundle, and
    /// the shell pid stored here is dropped by
    /// `ChromiumHelperFilter.tapSelection`. Logs that need the
    /// actual tap set should rely on the vendored package's own
    /// `"App audio tap: N PID(s) [...]"` entry, which is written
    /// at start time. When built with `init(targetPID:)`, the tap
    /// covers this single PID.
    public let targetPID: pid_t
    /// Where the Float32 LE PCM lands. Caller owns the directory;
    /// `SystemAudioRecorder` creates the file with mode `0o600`.
    public let outputURL: URL

    /// Resolves the full list of PIDs to pass to `AppAudioCapture`
    /// at `start()` time. Two production inits populate it:
    ///
    ///   - `init(target:)` walks the target bundle at `start()` time
    ///     via `ProcessTreeEnumerator.pidsRooted(in:)` and then runs
    ///     `ChromiumHelperFilter.tapSelection` so Electron-shaped
    ///     call clients (Teams 2.x, future Discord/Slack) tap the
    ///     audio-service + renderer helpers rather than the silent
    ///     shell. Native apps (Zoom) fall through the filter
    ///     unchanged and get every PID under the bundle — important
    ///     because Zoom's call audio comes from `caphost.app`
    ///     under `Contents/Frameworks/`.
    ///
    ///   - `init(targetPID:)` returns a single-element list, for a
    ///     caller that already knows the exact PID to cover.
    ///
    /// The closure runs on the caller's thread inside `start()`.
    private let pidResolver: @Sendable () -> [pid_t]

    // MARK: - Lock-protected mutable state
    //
    // `AppAudioCapture` posts its lifecycle callbacks on the main
    // queue, while the recording coordinator will call `start()` and
    // `stop()` from its own actor. Those two contexts can genuinely
    // overlap — a watchdog give-up can arrive while a `stop()` is in
    // flight — so every reader of `_capture`, `_fileHandle`, and the
    // two `onXxx` callbacks has to go through the lock. Mirrors the
    // pattern `MicRecorder` already uses for the same reason.
    private let lock = NSLock()
    private var _capture: AppAudioCapture?
    private var _fileHandle: FileHandle?
    private var _onGiveUp: (@Sendable () -> Void)?
    private var _onSilentTrackWatchdogGaveUp: (@Sendable () -> Void)?
    private var _liveSink: LiveAudioSink?
    private var _recordingStart: UInt64?

    /// Fired on the main queue when the vendored restart budget was
    /// exhausted — same semantics as `AppAudioCapture.onGiveUp`.
    /// Set before `start()`; the recorder never calls back after
    /// `stop()` returns. Thread-safe via `lock`.
    public var onGiveUp: (@Sendable () -> Void)? {
        get { lock.withLock { _onGiveUp } }
        set { lock.withLock { _onGiveUp = newValue } }
    }

    /// Fired on the main queue when the vendored silent-track
    /// watchdog stopped rebuilding the tap because its rebuilds did
    /// not restore signal. Not terminal — the channel still captures
    /// (zeros). Same semantics as
    /// `AppAudioCapture.onSilentTrackWatchdogGaveUp`. Thread-safe via `lock`.
    public var onSilentTrackWatchdogGaveUp: (@Sendable () -> Void)? {
        get { lock.withLock { _onSilentTrackWatchdogGaveUp } }
        set { lock.withLock { _onSilentTrackWatchdogGaveUp = newValue } }
    }

    /// SPEC §6.4 diagnostics tap. The vendored `AppAudioCapture` invokes
    /// this closure synchronously from the CATap IOProc with the same
    /// 16 kHz mono Float32 samples it writes to the output fd (see
    /// `AppAudioCapture+LiveSink.swift`). Must be non-blocking.
    ///
    /// Must be set before `start()`: the value is captured into the
    /// vendored `AppAudioCapture` by value at construction time, so a
    /// later assignment is a no-op. The setter precondition guards
    /// against that silently-wrong case.
    public var liveSink: LiveAudioSink? {
        get { lock.withLock { _liveSink } }
        set {
            lock.withLock {
                precondition(
                    _capture == nil,
                    "SystemAudioRecorder.liveSink must be set before start(); vendored AppAudioCapture captures it by value."
                )
                _liveSink = newValue
            }
        }
    }

    /// See `LaneBRecording.recordingStart`. Thread-safe via `lock`.
    public var recordingStart: UInt64? {
        get { lock.withLock { _recordingStart } }
        set { lock.withLock { _recordingStart = newValue } }
    }

    /// Production init: tap the full process tree of a call client
    /// detected by `CallTargetDetector`. See `pidResolver` for why
    /// a single-PID tap is not enough.
    public init(target: CallTargetDetector.Target, outputURL: URL) {
        self.targetPID = target.processIdentifier
        self.outputURL = outputURL
        self.pidResolver = {
            let rooted = ProcessTreeEnumerator.pidsRooted(in: target.bundleURL)
            // `tapSelection` is a no-op on a set with no Chromium
            // audio-service helper (every native app, Zoom
            // included), so this path works for both supported
            // clients without branching on bundle id.
            return ChromiumHelperFilter.tapSelection(
                rooted,
                includeRenderers: true
            ).kept
        }
    }

    /// Direct-PID init: tap exactly `targetPID` without consulting
    /// any bundle. One production caller:
    ///
    ///   - The Settings "Check now" button taps `getpid()` as a
    ///     cheap probe of the current SAR TCC grant — the HAL rejects
    ///     the create with `kAudioHardwareNoAccessError` on a denied
    ///     grant, which is what the probe keys on. A self-tap over a
    ///     process emitting no audio never surfaces `noProcessesToTap`
    ///     (the PID is live) and the silent-track watchdog fires only
    ///     after the recorder has already been destroyed by the probe.
    public init(targetPID: pid_t, outputURL: URL) {
        self.targetPID = targetPID
        self.outputURL = outputURL
        self.pidResolver = { [targetPID] }
    }

    /// Opens the output file, creates the tap, and starts the
    /// capture. Must be balanced by exactly one `stop()` call.
    public func start() throws {
        try lock.withLock {
            precondition(_capture == nil, "SystemAudioRecorder.start() called twice")

            // Create the file with 0600 so the fd we hand to the
            // vendored code already has the right permissions —
            // SPEC §12 is non-negotiable and setting it after-the-
            // fact leaves a brief window where the file is world-
            // readable.
            let fm = FileManager.default
            let created = fm.createFile(
                atPath: outputURL.path,
                contents: nil,
                attributes: [.posixPermissions: NSNumber(value: 0o600 as UInt16)]
            )
            guard created else {
                throw Error.outputFileNotCreatable(
                    path: outputURL.path,
                    message: "FileManager.createFile returned false"
                )
            }

            let handle: FileHandle
            do {
                handle = try FileHandle(forWritingTo: outputURL)
            } catch {
                try? fm.removeItem(at: outputURL)
                throw Error.outputFileNotCreatable(
                    path: outputURL.path,
                    message: error.localizedDescription)
            }

            let pids = pidResolver()
            guard !pids.isEmpty else {
                handle.closeFile()
                try? fm.removeItem(at: outputURL)
                throw Error.noProcessesToTap
            }

            let capture = AppAudioCapture(
                pids: pids,
                outputFileDescriptor: handle.fileDescriptor,
                // 48 kHz / 2ch is the recommended CATap input; the
                // vendored IOProc resamples + downmixes to 16 kHz
                // mono Float32 before writing to this fd.
                sampleRate: 48_000,
                channels: 2,
                debugLogging: false,
                liveSink: _liveSink
            )
            if let _recordingStart { capture.beginTrack(atHostTicks: _recordingStart) }
            // Callbacks read the user-visible closures through the
            // lock so a concurrent setter cannot see a half-written
            // reference. `[weak self]` keeps a give-up from pinning
            // the recorder alive past `stop()`.
            capture.onGiveUp = { [weak self] in self?.onGiveUp?() }
            capture.onSilentTrackWatchdogGaveUp = { [weak self] in
                self?.onSilentTrackWatchdogGaveUp?()
            }

            do {
                try capture.start()
            } catch {
                handle.closeFile()
                try? fm.removeItem(at: outputURL)
                throw Self.mapStartError(error)
            }

            _fileHandle = handle
            _capture = capture
        }
    }

    /// Stops the capture, drains the write queue, and closes the
    /// output file. Idempotent — redundant calls are no-ops, which
    /// matches `MicRecorder` and makes the facade safe for retry
    /// paths.
    public func stop() {
        // Snapshot the resources under the lock, release outside.
        // Vendored `AppAudioCapture.stop()` blocks on its write
        // queue drain, which can take a few ms — holding our lock
        // there would starve a main-queue give-up callback racing
        // against us, exactly the deadlock pattern MicRecorder also
        // avoids.
        let (capture, handle) = lock.withLock {
            () -> (AppAudioCapture?, FileHandle?) in
            let c = _capture
            let h = _fileHandle
            _capture = nil
            _fileHandle = nil
            return (c, h)
        }
        guard let capture else { return }
        capture.stop()
        // Vendored `stop()` already drained its write queue, so the
        // fd carries no pending buffers at this point.
        handle?.closeFile()
    }

    /// True while `start()` has run and `stop()` has not. Does not
    /// reflect the vendored capture's internal `isRunning` flag — a
    /// give-up flips that off but keeps the file handle open until
    /// the facade tears down.
    public var isRunning: Bool { lock.withLock { _capture != nil } }

    /// `kAudioHardwareNoAccessError` from
    /// `<CoreAudio/AudioHardwareBase.h>` — OSStatus four-char code
    /// `'nacc'` = 0x6E616363. Hard-coded here because the Swift
    /// overlay does not re-export the C constant on macOS 14.2 and we
    /// do not want to introduce an Objective-C shim just for one
    /// integer. Verified against the C header at vendor time.
    private static let noAccessOSStatus: Int = 0x6E61_6363

    /// Maps HAL failures from `AppAudioCapture.start()` onto Jyst's
    /// own error cases. The vendored code throws `NSError` with
    /// domain `"audiotap"` and the OSStatus in `code`; the TCC-denied
    /// case shows up as `kAudioHardwareNoAccessError`. Everything
    /// else is a generic `.tapCreateFailed`.
    private static func mapStartError(_ error: Swift.Error) -> Error {
        let ns = error as NSError
        if ns.code == noAccessOSStatus {
            return .systemAudioRecordingDenied
        }
        return .tapCreateFailed(message: ns.localizedDescription)
    }
}
