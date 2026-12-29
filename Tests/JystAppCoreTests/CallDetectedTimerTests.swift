// SPEC §10.5 / Issue #39 — the call-detected countdown reducer.

import Foundation
import Testing

@testable import JystAppCore

@Suite("CallDetectedTimer — SPEC §10.5 / Issue #39")
struct CallDetectedTimerTests {
    typealias Timer = CallDetectedTimer

    // MARK: - startFresh

    @Test("startFresh from idle → running at the given seconds")
    func startFreshFromIdle() {
        let s = Timer.apply(event: .startFresh(totalSeconds: 30), to: .idle)
        #expect(s == .running(remainingSeconds: 30))
        #expect(Timer.visibleSeconds(in: s) == 30)
        #expect(Timer.wantsTicker(in: s))
    }

    @Test("startFresh overrides a previous running state (new prompt mid-timer)")
    func startFreshOverridesRunning() {
        let s = Timer.apply(
            event: .startFresh(totalSeconds: 30), to: .running(remainingSeconds: 7))
        #expect(s == .running(remainingSeconds: 30))
    }

    @Test("startFresh overrides a paused state (new prompt while hovering)")
    func startFreshOverridesPaused() {
        let s = Timer.apply(
            event: .startFresh(totalSeconds: 30), to: .pausedByHover(remainingSeconds: 12))
        #expect(s == .running(remainingSeconds: 30))
    }

    @Test("startFresh overrides expired (re-arms after a prior expiry)")
    func startFreshOverridesExpired() {
        let s = Timer.apply(event: .startFresh(totalSeconds: 30), to: .expired)
        #expect(s == .running(remainingSeconds: 30))
    }

    @Test("startFresh with zero seconds short-circuits to expired (no trap)")
    func startFreshZeroSecondsExpires() {
        let s = Timer.apply(event: .startFresh(totalSeconds: 0), to: .idle)
        #expect(s == .expired)
    }

    @Test("startFresh with negative seconds short-circuits to expired (no trap)")
    func startFreshNegativeSecondsExpires() {
        let s = Timer.apply(event: .startFresh(totalSeconds: -5), to: .idle)
        #expect(s == .expired)
    }

    // MARK: - tickOneSecond

    @Test("tick from running decrements by one")
    func tickDecrements() {
        let s = Timer.apply(event: .tickOneSecond, to: .running(remainingSeconds: 10))
        #expect(s == .running(remainingSeconds: 9))
    }

    @Test("tick that would drop to zero transitions to expired")
    func tickExpiresAtOne() {
        let s = Timer.apply(event: .tickOneSecond, to: .running(remainingSeconds: 1))
        #expect(s == .expired)
        #expect(Timer.visibleSeconds(in: s) == nil)
        #expect(!Timer.wantsTicker(in: s))
        #expect(Timer.isExpired(s))
    }

    @Test("tick while paused is a no-op (countdown frozen during hover)")
    func tickWhilePausedIsNoop() {
        let s = Timer.apply(event: .tickOneSecond, to: .pausedByHover(remainingSeconds: 10))
        #expect(s == .pausedByHover(remainingSeconds: 10))
    }

    @Test("tick while idle / expired is a no-op")
    func tickOnTerminalStatesIsNoop() {
        #expect(Timer.apply(event: .tickOneSecond, to: .idle) == .idle)
        #expect(Timer.apply(event: .tickOneSecond, to: .expired) == .expired)
    }

    // MARK: - hoverEntered / hoverExited

    @Test("hover enter while running pauses, hiding the visible seconds")
    func hoverEnterPauses() {
        let s = Timer.apply(event: .hoverEntered, to: .running(remainingSeconds: 23))
        #expect(s == .pausedByHover(remainingSeconds: 23))
        #expect(Timer.visibleSeconds(in: s) == nil, "SPEC §10.5: countdown hidden on hover")
        #expect(!Timer.wantsTicker(in: s), "ticker must stop while paused")
    }

    @Test("hover exit while paused resumes from the paused value")
    func hoverExitResumesFromPausedValue() {
        let s = Timer.apply(event: .hoverExited, to: .pausedByHover(remainingSeconds: 12))
        #expect(s == .running(remainingSeconds: 12))
        #expect(Timer.visibleSeconds(in: s) == 12)
        #expect(Timer.wantsTicker(in: s))
    }

    @Test("hover enter while idle / paused / expired is a no-op")
    func hoverEnterOnNonRunningStatesIsNoop() {
        #expect(Timer.apply(event: .hoverEntered, to: .idle) == .idle)
        #expect(
            Timer.apply(event: .hoverEntered, to: .pausedByHover(remainingSeconds: 5))
                == .pausedByHover(remainingSeconds: 5))
        #expect(Timer.apply(event: .hoverEntered, to: .expired) == .expired)
    }

    @Test("hover exit while running / idle / expired is a no-op")
    func hoverExitOnNonPausedStatesIsNoop() {
        #expect(
            Timer.apply(event: .hoverExited, to: .running(remainingSeconds: 5))
                == .running(remainingSeconds: 5))
        #expect(Timer.apply(event: .hoverExited, to: .idle) == .idle)
        #expect(Timer.apply(event: .hoverExited, to: .expired) == .expired)
    }

    // MARK: - cancel

    @Test("cancel from any state drops to idle")
    func cancelAlwaysGoesIdle() {
        #expect(Timer.apply(event: .cancel, to: .idle) == .idle)
        #expect(Timer.apply(event: .cancel, to: .running(remainingSeconds: 7)) == .idle)
        #expect(
            Timer.apply(event: .cancel, to: .pausedByHover(remainingSeconds: 7)) == .idle)
        #expect(Timer.apply(event: .cancel, to: .expired) == .idle)
    }

    // MARK: - Scripted Issue #39 flows

    @Test("Issue #39 happy path: start → tick to 28 → hover pauses → hover exit → tick to 27")
    func hoverPauseResumeScript() {
        var s: Timer.State = .idle
        s = Timer.apply(event: .startFresh(totalSeconds: 30), to: s)
        #expect(s == .running(remainingSeconds: 30))

        s = Timer.apply(event: .tickOneSecond, to: s)
        s = Timer.apply(event: .tickOneSecond, to: s)
        #expect(s == .running(remainingSeconds: 28))
        #expect(Timer.visibleSeconds(in: s) == 28)

        s = Timer.apply(event: .hoverEntered, to: s)
        #expect(s == .pausedByHover(remainingSeconds: 28))
        #expect(Timer.visibleSeconds(in: s) == nil)

        // Even if ticks fired during hover (racy ordering with the
        // coordinator's `wantsTicker` check), they stay no-ops.
        s = Timer.apply(event: .tickOneSecond, to: s)
        s = Timer.apply(event: .tickOneSecond, to: s)
        #expect(s == .pausedByHover(remainingSeconds: 28))

        s = Timer.apply(event: .hoverExited, to: s)
        #expect(s == .running(remainingSeconds: 28))

        s = Timer.apply(event: .tickOneSecond, to: s)
        #expect(s == .running(remainingSeconds: 27))
    }

    @Test(
        "Issue #39 expiry path: start at 3 → tick ×3 → expired; Timer.isExpired fires exactly once"
    )
    func expiryFiresOnceAtZero() {
        var s: Timer.State = Timer.apply(event: .startFresh(totalSeconds: 3), to: .idle)
        s = Timer.apply(event: .tickOneSecond, to: s)
        #expect(s == .running(remainingSeconds: 2))
        #expect(!Timer.isExpired(s))

        s = Timer.apply(event: .tickOneSecond, to: s)
        #expect(s == .running(remainingSeconds: 1))
        #expect(!Timer.isExpired(s))

        s = Timer.apply(event: .tickOneSecond, to: s)
        #expect(s == .expired)
        #expect(Timer.isExpired(s))

        // Subsequent ticks stay expired but don't "re-fire" — the
        // coordinator compares old-vs-new state on each apply to
        // detect the single rising edge from .running → .expired.
        s = Timer.apply(event: .tickOneSecond, to: s)
        #expect(s == .expired)
    }

    @Test("Issue #39 close-before-expiry: start → tick → cancel; next startFresh is clean 30")
    func closeThenReopenStartsFresh() {
        var s: Timer.State = Timer.apply(event: .startFresh(totalSeconds: 30), to: .idle)
        s = Timer.apply(event: .tickOneSecond, to: s)
        s = Timer.apply(event: .tickOneSecond, to: s)
        #expect(s == .running(remainingSeconds: 28))

        s = Timer.apply(event: .cancel, to: s)
        #expect(s == .idle, "close must drop to idle so the countdown cannot fire silently")

        // User re-opens the popover; coordinator fires a new startFresh.
        s = Timer.apply(event: .startFresh(totalSeconds: 30), to: s)
        #expect(
            s == .running(remainingSeconds: 30),
            "SPEC §10.5: re-open restarts at the full total, not the paused remainder")
    }
}
