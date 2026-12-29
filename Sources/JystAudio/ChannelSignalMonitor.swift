// Lane A / Lane B signal diagnostics (SPEC §6.4). Watches both channels
// for digital silence and reports a per-lane health state the UI can
// render as the amber lane warning (§10.5).
//
// SPEC §6.4 rule: warn when one channel drops to digital silence *while
// the other is active*. "Both silent" is a normal meeting pause (user
// quiet + listener quiet + waiting-for-host); we don't warn on it.
//
// Thresholds (SPEC §6.4 amendment in this PR):
//   - RMS 0.0005 (~-66 dBFS) separates numeric noise from real signal.
//   - 30 s silent debounce. Listener stretches in normal meetings can be
//     long — see [[feedback-generous-silence-debounce]]. The vendored
//     SilentTrackWatchdogPolicy uses 60 s for a less-sensitive channel
//     watchdog; 30 s is our UI-side compromise and is easy to bump.
//   - "Other-active window" matches silent debounce: we warn on Lane X
//     only if Lane Y had signal within the last 30 s. Simplest mental
//     model: during the silent window on this lane, did the other lane
//     carry signal? If yes → warn. If no → both-silent, don't warn.
//
// Threading: push* methods are called from audio-callback threads (the
// vendored `AppAudioCapture.liveSink` for Lane B, `AVAudioEngine`'s
// input tap for Lane A). They must be non-blocking. The internal state
// is lock-protected; `state(at:)` is safe to call from any thread.

import Foundation

public final class ChannelSignalMonitor: @unchecked Sendable {
    public enum LaneState: Sendable, Equatable {
        case hasSignal
        case silent
        case notApplicable
    }

    public struct State: Sendable, Equatable {
        public var laneA: LaneState
        public var laneB: LaneState

        public init(laneA: LaneState, laneB: LaneState) {
            self.laneA = laneA
            self.laneB = laneB
        }

        public static let healthyBothLanes = State(laneA: .hasSignal, laneB: .hasSignal)
    }

    /// Below this, samples are treated as digital silence. 0.0005 ≈ -66 dBFS,
    /// well below any normal speech or call audio and above numeric noise
    /// from the resampler / converter.
    public static let rmsThreshold: Float = 0.0005

    /// A lane is .silent only after this many seconds without a sample
    /// above `rmsThreshold`. Same window applies to the "other-active" gate.
    public static let silentDebounce: TimeInterval = 30

    /// Whether Lane B is in scope for this session. Lane B is best-effort —
    /// if no call client was detected at Start, the recorder runs Lane A
    /// only and `laneBApplicable` is false; the monitor reports
    /// `laneB == .notApplicable` so the UI knows not to render a warning.
    public let laneBApplicable: Bool

    private let startedAt: Date
    private let lock = NSLock()
    private var _lastLaneASignal: Date?
    private var _lastLaneBSignal: Date?

    public init(laneBApplicable: Bool, startedAt: Date = Date()) {
        self.laneBApplicable = laneBApplicable
        self.startedAt = startedAt
    }

    // MARK: - Audio callbacks (non-blocking)

    /// Called from `MicRecorder`'s AVAudioEngine input tap. Reads the
    /// buffer's RMS; if above threshold, records `now` as Lane A's most
    /// recent signal timestamp. No allocation, no logging.
    public func pushLaneA(samples: UnsafeBufferPointer<Float>, now: Date = Date()) {
        guard rms(samples: samples) >= Self.rmsThreshold else { return }
        lock.withLock { _lastLaneASignal = now }
    }

    /// Called from the vendored `AppAudioCapture.liveSink`. The sink
    /// delivers pre-resampled 16 kHz mono Float32 samples, matching what
    /// the file fd receives. Same RMS gate as Lane A. Takes an
    /// `UnsafeBufferPointer` so the audio-callback thread doesn't do
    /// an extra ARC retain on top of the vendored package's allocation
    /// — call sites pass `monoSamples.withUnsafeBufferPointer { … }`.
    public func pushLaneB(samples: UnsafeBufferPointer<Float>, now: Date = Date()) {
        guard rms(samples: samples) >= Self.rmsThreshold else { return }
        lock.withLock { _lastLaneBSignal = now }
    }

    // MARK: - State query

    /// Seconds since the most recent signal on EITHER lane. Used by
    /// SPEC §6.3's dual auto-stop — when this exceeds the user-chosen
    /// "Stop after silence" setting, `RecordingCoordinator` ends the
    /// session. Lane B is ignored when `laneBApplicable` is false, so
    /// a Lane A-only session still auto-stops on Lane A silence alone.
    /// When neither lane has recorded signal yet, counts from
    /// `startedAt` — so a session that starts with the mic muted
    /// doesn't record forever.
    public func timeSinceLastSignalEitherLane(at now: Date = Date()) -> TimeInterval {
        let (lastA, lastB) = lock.withLock { (_lastLaneASignal, _lastLaneBSignal) }
        var most: Date = startedAt
        if let lastA, lastA > most { most = lastA }
        if laneBApplicable, let lastB, lastB > most { most = lastB }
        return now.timeIntervalSince(most)
    }

    /// Computes the current per-lane health. Pure function of the
    /// recorded timestamps and `now` — safe to call repeatedly from a
    /// 1 Hz ticker without state churn.
    public func state(at now: Date = Date()) -> State {
        let (lastA, lastB) = lock.withLock { (_lastLaneASignal, _lastLaneBSignal) }
        let laneA = laneState(
            lastSignal: lastA,
            otherLastSignal: lastB,
            otherApplicable: laneBApplicable,
            now: now
        )
        let laneB: LaneState =
            laneBApplicable
            ? laneState(
                lastSignal: lastB,
                otherLastSignal: lastA,
                otherApplicable: true,
                now: now
            )
            : .notApplicable
        return State(laneA: laneA, laneB: laneB)
    }

    // MARK: - Internals

    private func laneState(
        lastSignal: Date?,
        otherLastSignal: Date?,
        otherApplicable: Bool,
        now: Date
    ) -> LaneState {
        // How long has this lane been silent? If it has never had
        // signal, measure from session start — so warmup doesn't
        // instantly fire a warning, and a lane that stays silent past
        // the debounce is treated the same way as one that lost signal.
        let silentFor: TimeInterval = now.timeIntervalSince(lastSignal ?? startedAt)
        guard silentFor >= Self.silentDebounce else { return .hasSignal }

        // Been silent long enough. Warn only if the other channel had
        // signal within the same window — otherwise it's a both-silent
        // meeting pause (host not arrived, listener stretch), not a
        // broken lane. SPEC §6.4: "if one channel drops to zero buffers
        // or digital silence while the other is active".
        guard otherApplicable, let otherLast = otherLastSignal else {
            return .hasSignal
        }
        let otherSilentFor = now.timeIntervalSince(otherLast)
        guard otherSilentFor < Self.silentDebounce else { return .hasSignal }

        return .silent
    }

    private func rms(samples: UnsafeBufferPointer<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumOfSquares: Float = 0
        for sample in samples {
            sumOfSquares += sample * sample
        }
        return (sumOfSquares / Float(samples.count)).squareRoot()
    }
}
