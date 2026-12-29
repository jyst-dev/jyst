// Pure state-machine for the call-detected popover's countdown.
//
// Extracted so the "hover pauses, hover-leave resumes, cancel on close,
// expire at 0" rules from SPEC §10.5 / Issue #39 are testable without
// touching `RecordingCoordinator` (which is Xcode-only) or spinning up
// actual timers. The coordinator wraps this reducer in a `Task.sleep`
// ticker and translates `State` back into `@Observable` properties for
// SwiftUI.

import Foundation

public enum CallDetectedTimer {
    public enum State: Sendable, Equatable {
        /// No countdown in flight. Resting state before a prompt
        /// arrives and after `.cancel` or `.expired`.
        case idle
        /// Counting down. The seconds value is strictly positive —
        /// a tick that would drop it to 0 transitions to `.expired`.
        case running(remainingSeconds: Int)
        /// Mouse is inside the popover; countdown is frozen on the
        /// value it had when hover started. SPEC §10.5: the `(28s)`
        /// text is hidden in this state — see `visibleSeconds`.
        case pausedByHover(remainingSeconds: Int)
        /// Reached 0 while running. Terminal — further ticks and
        /// hover events are no-ops until `startFresh` resets.
        case expired
    }

    public enum Event: Sendable {
        /// New prompt — start a fresh countdown from the configured
        /// total. Overrides any prior state.
        case startFresh(totalSeconds: Int)
        /// Advance one second. No-op unless `.running`.
        case tickOneSecond
        /// Mouse entered the popover. No-op unless `.running`.
        case hoverEntered
        /// Mouse left the popover. No-op unless `.pausedByHover`.
        case hoverExited
        /// Popover closed or coordinator left `.callDetected`.
        /// Always drops to `.idle`.
        case cancel
    }

    /// Fold an event into the state. Pure function — no clock, no
    /// async. The coordinator calls this on every ticker tick, every
    /// hover event, and every cancel.
    public static func apply(event: Event, to state: State) -> State {
        switch (event, state) {
        case (.startFresh(let n), _):
            // `startFresh(0)` or a negative value means "no time left",
            // which is semantically `.expired`. Avoids a trap in the
            // public reducer if a future call site forgets to clamp
            // (settings UI, scripting the reducer directly, tests).
            return n > 0 ? .running(remainingSeconds: n) : .expired

        case (.tickOneSecond, .running(let n)):
            let next = n - 1
            return next <= 0 ? .expired : .running(remainingSeconds: next)
        case (.tickOneSecond, _):
            return state

        case (.hoverEntered, .running(let n)):
            return .pausedByHover(remainingSeconds: n)
        case (.hoverEntered, _):
            return state

        case (.hoverExited, .pausedByHover(let n)):
            return .running(remainingSeconds: n)
        case (.hoverExited, _):
            return state

        case (.cancel, _):
            return .idle
        }
    }

    /// The value the Not-now row should render as its trailing
    /// countdown — `nil` suppresses the text entirely. Only `.running`
    /// has a visible number; hover hides it (SPEC §10.5 hover rule),
    /// and `.idle` / `.expired` have nothing to show.
    public static func visibleSeconds(in state: State) -> Int? {
        if case .running(let n) = state { return n }
        return nil
    }

    /// True in states where the ticker should be running and firing
    /// `tickOneSecond` events every second. The coordinator checks
    /// this after every `apply` to decide whether to spawn / cancel
    /// its `Task.sleep` loop.
    public static func wantsTicker(in state: State) -> Bool {
        if case .running = state { return true }
        return false
    }

    /// True when the timer has just expired. The coordinator checks
    /// this after every `apply` to fire its `dismissDetectedCall`
    /// path exactly once per expiry.
    public static func isExpired(_ state: State) -> Bool {
        state == .expired
    }
}
