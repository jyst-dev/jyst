import Foundation
import Testing

@testable import JystAudio

@Suite("ChannelSignalMonitor — SPEC §6.4 lane diagnostics")
struct ChannelSignalMonitorTests {
    // MARK: - Fixtures

    private static let start = Date(timeIntervalSinceReferenceDate: 0)
    private static let debounce = ChannelSignalMonitor.silentDebounce
    private static let threshold = ChannelSignalMonitor.rmsThreshold

    /// Returns a mono Float32 buffer whose RMS is `rms`. Deterministic
    /// (constant signal), good enough for threshold crossing tests.
    private func constantSignal(rms: Float, count: Int = 160) -> [Float] {
        Array(repeating: rms, count: count)
    }

    private func pushLaneA(_ monitor: ChannelSignalMonitor, rms: Float, at date: Date) {
        let samples = constantSignal(rms: rms)
        samples.withUnsafeBufferPointer { buf in
            monitor.pushLaneA(samples: buf, now: date)
        }
    }

    private func pushLaneB(_ monitor: ChannelSignalMonitor, rms: Float, at date: Date) {
        let samples = constantSignal(rms: rms)
        samples.withUnsafeBufferPointer { buf in
            monitor.pushLaneB(samples: buf, now: date)
        }
    }

    // MARK: - Lane-B applicability

    @Test("Lane B reports .notApplicable when the session is Lane A only")
    func laneBNotApplicable() {
        let monitor = ChannelSignalMonitor(laneBApplicable: false, startedAt: Self.start)
        let state = monitor.state(at: Self.start.addingTimeInterval(60))
        #expect(state.laneB == .notApplicable)
    }

    // MARK: - Silent debounce (within and past)

    @Test("Both lanes report .hasSignal before the debounce window elapses")
    func bothHasSignalEarly() {
        let monitor = ChannelSignalMonitor(laneBApplicable: true, startedAt: Self.start)
        // Just after start, nothing pushed yet — optimistic .hasSignal
        // so warmup doesn't trigger a warning.
        let state = monitor.state(at: Self.start.addingTimeInterval(Self.debounce - 1))
        #expect(state.laneA == .hasSignal)
        #expect(state.laneB == .hasSignal)
    }

    @Test("A silent lane without the other active stays .hasSignal (both-silent is fine)")
    func bothSilentPastDebounceStaysOK() {
        let monitor = ChannelSignalMonitor(laneBApplicable: true, startedAt: Self.start)
        // No pushes at all — both lanes have been silent for 60 s.
        // SPEC §6.4 "other-active" gate: no warning when both are silent.
        let state = monitor.state(at: Self.start.addingTimeInterval(60))
        #expect(state.laneA == .hasSignal)
        #expect(state.laneB == .hasSignal)
    }

    // MARK: - Threshold gate (RMS above/below)

    @Test("Push below RMS threshold does not count as signal")
    func pushBelowThresholdIgnored() {
        let monitor = ChannelSignalMonitor(laneBApplicable: true, startedAt: Self.start)
        // Push a constant below-threshold buffer every second — this
        // simulates background DC / near-silent output. The lane should
        // be treated as silent, and with the other lane also silent,
        // state stays .hasSignal per the other-active gate.
        var t = Self.start
        for _ in 0..<40 {
            t = t.addingTimeInterval(1)
            pushLaneA(monitor, rms: Self.threshold / 2, at: t)
        }
        let state = monitor.state(at: t)
        #expect(state.laneA == .hasSignal)  // other-active gate (both silent → no warn)
    }

    @Test("Push above RMS threshold counts as signal")
    func pushAboveThresholdCounts() {
        let monitor = ChannelSignalMonitor(laneBApplicable: true, startedAt: Self.start)
        let active = Self.start.addingTimeInterval(1)
        pushLaneA(monitor, rms: Self.threshold * 10, at: active)
        // Immediately after → hasSignal.
        #expect(monitor.state(at: active).laneA == .hasSignal)
        // 29 s later → still within debounce window, hasSignal.
        #expect(monitor.state(at: active.addingTimeInterval(29)).laneA == .hasSignal)
    }

    // MARK: - The core §6.4 rule: one silent, other active

    @Test(
        "Lane B goes .silent when Lane A keeps signal past the debounce (classic SAR-denied shape)"
    )
    func laneBSilentWhileLaneAActive() {
        let monitor = ChannelSignalMonitor(laneBApplicable: true, startedAt: Self.start)
        // Lane A talks every second for 35 s; Lane B never has signal.
        var t = Self.start
        for _ in 0..<35 {
            t = t.addingTimeInterval(1)
            pushLaneA(monitor, rms: Self.threshold * 10, at: t)
        }
        // At t = 35 s, Lane A was active 1 s ago, Lane B has been silent
        // since start. Debounce (30 s) has elapsed for B → amber.
        let state = monitor.state(at: t)
        #expect(state.laneA == .hasSignal)
        #expect(state.laneB == .silent)
    }

    @Test("Lane A goes .silent when Lane B keeps signal past the debounce (mic muted)")
    func laneASilentWhileLaneBActive() {
        let monitor = ChannelSignalMonitor(laneBApplicable: true, startedAt: Self.start)
        var t = Self.start
        for _ in 0..<35 {
            t = t.addingTimeInterval(1)
            pushLaneB(monitor, rms: Self.threshold * 10, at: t)
        }
        let state = monitor.state(at: t)
        #expect(state.laneA == .silent)
        #expect(state.laneB == .hasSignal)
    }

    // MARK: - Recovery on signal return

    @Test("Lane flips back to .hasSignal on the first above-threshold push")
    func recoveryOnSignalReturn() {
        let monitor = ChannelSignalMonitor(laneBApplicable: true, startedAt: Self.start)
        // Lane A active for 35 s, Lane B silent → B amber.
        var t = Self.start
        for _ in 0..<35 {
            t = t.addingTimeInterval(1)
            pushLaneA(monitor, rms: Self.threshold * 10, at: t)
        }
        #expect(monitor.state(at: t).laneB == .silent)

        // Lane B returns.
        t = t.addingTimeInterval(1)
        pushLaneB(monitor, rms: Self.threshold * 10, at: t)
        #expect(monitor.state(at: t).laneB == .hasSignal)
    }

    // MARK: - Listening-stretch tolerance (the user's requested behavior)

    @Test(
        "20 s listener stretch on Lane A does not warn even when Lane B carries meeting audio"
    )
    func listenerStretchWithinDebounce() {
        let monitor = ChannelSignalMonitor(laneBApplicable: true, startedAt: Self.start)
        // Simulate: user talks for 2 s, then listens quietly for 20 s
        // while Lane B carries the room's audio. Should NOT warn — 20 s
        // listener gap is normal, well under the 30 s debounce.
        var t = Self.start
        for _ in 0..<2 {
            t = t.addingTimeInterval(1)
            pushLaneA(monitor, rms: Self.threshold * 10, at: t)
        }
        for _ in 0..<20 {
            t = t.addingTimeInterval(1)
            pushLaneB(monitor, rms: Self.threshold * 10, at: t)
        }
        let state = monitor.state(at: t)
        #expect(state.laneA == .hasSignal)
        #expect(state.laneB == .hasSignal)
    }

    @Test("31 s listener stretch triggers Lane A warning (threshold boundary)")
    func listenerStretchExceedsDebounce() {
        let monitor = ChannelSignalMonitor(laneBApplicable: true, startedAt: Self.start)
        // User talks briefly, then listens for 31 s while others talk.
        // 31 > debounce (30) → Lane A amber.
        var t = Self.start
        pushLaneA(monitor, rms: Self.threshold * 10, at: t.addingTimeInterval(1))
        t = t.addingTimeInterval(1)
        for _ in 0..<31 {
            t = t.addingTimeInterval(1)
            pushLaneB(monitor, rms: Self.threshold * 10, at: t)
        }
        let state = monitor.state(at: t)
        #expect(state.laneA == .silent)
        #expect(state.laneB == .hasSignal)
    }

    // MARK: - Dual auto-stop (SPEC §6.3)

    @Test func timeSinceLastSignalFallsBackToSessionStartWhenNoAudio() {
        let monitor = ChannelSignalMonitor(laneBApplicable: true, startedAt: Self.start)
        // No pushes ever — counts from session start.
        let twenty = Self.start.addingTimeInterval(20)
        #expect(monitor.timeSinceLastSignalEitherLane(at: twenty) == 20)
    }

    @Test func timeSinceLastSignalTracksMostRecentAcrossLanes() {
        let monitor = ChannelSignalMonitor(laneBApplicable: true, startedAt: Self.start)
        // Lane A has signal at t=5, Lane B at t=10. The newer wins.
        pushLaneA(monitor, rms: Self.threshold * 10, at: Self.start.addingTimeInterval(5))
        pushLaneB(monitor, rms: Self.threshold * 10, at: Self.start.addingTimeInterval(10))
        let elapsed = monitor.timeSinceLastSignalEitherLane(
            at: Self.start.addingTimeInterval(70))
        #expect(elapsed == 60)
    }

    @Test func timeSinceLastSignalIgnoresLaneBWhenNotApplicable() {
        let monitor = ChannelSignalMonitor(laneBApplicable: false, startedAt: Self.start)
        // Lane B push would be newer, but Lane B is not applicable so
        // it is ignored — a lane-A-only session can still auto-stop.
        pushLaneA(monitor, rms: Self.threshold * 10, at: Self.start.addingTimeInterval(5))
        pushLaneB(monitor, rms: Self.threshold * 10, at: Self.start.addingTimeInterval(50))
        let elapsed = monitor.timeSinceLastSignalEitherLane(
            at: Self.start.addingTimeInterval(70))
        #expect(elapsed == 65)  // 70 - 5, Lane B at 50 ignored
    }

    @Test func timeSinceLastSignalIsZeroImmediatelyAfterPush() {
        let monitor = ChannelSignalMonitor(laneBApplicable: true, startedAt: Self.start)
        let t = Self.start.addingTimeInterval(42)
        pushLaneA(monitor, rms: Self.threshold * 10, at: t)
        #expect(monitor.timeSinceLastSignalEitherLane(at: t) == 0)
    }
}
