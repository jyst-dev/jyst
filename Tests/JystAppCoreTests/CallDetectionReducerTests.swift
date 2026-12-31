// SPEC §10.5 / Issue #37 — the auto-open popover reducer.
//
// Exercises the full state-machine surface of
// `CallDetectionReducer` end to end: `.active`/`.none` monitor edges,
// flow settle-back, popover disappearance, explicit Not-now, and the
// manual-Start dismissal that keeps settleAfterFlow from re-prompting
// the meeting the user just finished recording.

import Foundation
import JystAudio
import Testing

@testable import JystAppCore

@Suite("CallDetectionReducer — SPEC §10.5 / Issue #37")
struct CallDetectionReducerTests {
    typealias Reducer = CallDetectionReducer
    typealias Facet = Reducer.CurrentFacet

    private static func zoom(callID: String = "zoom-1", pid: pid_t = 123)
        -> CallActivityMonitor.CallActivity.Instance
    {
        CallActivityMonitor.CallActivity.Instance(
            bundleIdentifier: "us.zoom.xos", processIdentifier: pid, callID: callID)
    }

    private static func teams(callID: String = "teams-1", pid: pid_t = 456)
        -> CallActivityMonitor.CallActivity.Instance
    {
        CallActivityMonitor.CallActivity.Instance(
            bundleIdentifier: "com.microsoft.teams2", processIdentifier: pid, callID: callID)
    }

    // MARK: - apply(activity:) — the headline path

    @Test(".idle + active Zoom → callDetected AND opens popover")
    func idleActiveOpensPopover() {
        let out = Reducer.apply(
            activity: .active(Self.zoom()),
            facet: .idle,
            state: Reducer.State()
        )
        #expect(out.facetChange == .toCallDetected(bundleIdentifier: "us.zoom.xos"))
        #expect(out.shouldOpenPopover)
        #expect(out.newState.activeCallInstance?.callID == "zoom-1")
        #expect(out.newState.dismissedCallIDs.isEmpty)
    }

    @Test(".callDetected + active different app → updates bundle, does NOT re-open popover")
    func zoomToTeamsFlipDoesNotReopenPopover() {
        let out = Reducer.apply(
            activity: .active(Self.teams()),
            facet: .callDetected(bundleIdentifier: "us.zoom.xos"),
            state: Reducer.State(activeCallInstance: Self.zoom())
        )
        #expect(out.facetChange == .toCallDetected(bundleIdentifier: "com.microsoft.teams2"))
        #expect(!out.shouldOpenPopover, "A→B flip must not re-trigger the popover")
    }

    @Test(".busy + active → no facet change, no popover (recording takes priority, SPEC §10.5)")
    func busyActiveDoesNothingUIWise() {
        let out = Reducer.apply(
            activity: .active(Self.zoom()),
            facet: .busy,
            state: Reducer.State()
        )
        #expect(out.facetChange == .none)
        #expect(!out.shouldOpenPopover)
        // Carry-state still records the instance so a later
        // settleAfterFlow can re-prompt once the user finishes.
        #expect(out.newState.activeCallInstance?.callID == "zoom-1")
    }

    @Test(".idle + active for a dismissed callID → no prompt, no popover")
    func dismissedCallIDSuppressesPrompt() {
        let out = Reducer.apply(
            activity: .active(Self.zoom(callID: "already-said-no")),
            facet: .idle,
            state: Reducer.State(dismissedCallIDs: ["already-said-no"])
        )
        #expect(out.facetChange == .none)
        #expect(!out.shouldOpenPopover)
        #expect(out.newState.activeCallInstance?.callID == "already-said-no")
    }

    @Test(".callDetected + .none → back to idle, dismissals cleared")
    func noneWhileOnPromptReturnsToIdle() {
        let out = Reducer.apply(
            activity: .none,
            facet: .callDetected(bundleIdentifier: "us.zoom.xos"),
            state: Reducer.State(
                activeCallInstance: Self.zoom(),
                dismissedCallIDs: ["zoom-1"]
            )
        )
        #expect(out.facetChange == .toIdle)
        #expect(!out.shouldOpenPopover)
        #expect(out.shouldClosePopover, "an ended call must not leave the Idle menu floating")
        #expect(out.newState.activeCallInstance == nil)
        #expect(out.newState.dismissedCallIDs.isEmpty)
    }

    @Test(".callDetected + a different, dismissed call → idle, closes popover")
    func promptedCallEndsWhileDismissedCallContinues() {
        // Not now on Teams, then Zoom prompts and ends. The monitor
        // falls back to the Teams call, which must not keep the Zoom
        // prompt on screen or be offered again.
        let teams = Self.teams(callID: "teams-1")
        let out = Reducer.apply(
            activity: .active(teams),
            facet: .callDetected(bundleIdentifier: "us.zoom.xos"),
            state: Reducer.State(
                activeCallInstance: Self.zoom(),
                dismissedCallIDs: ["teams-1"]
            )
        )
        #expect(out.facetChange == .toIdle)
        #expect(out.shouldClosePopover)
        #expect(!out.shouldOpenPopover)
        #expect(out.newState.activeCallInstance == teams)
        #expect(out.newState.dismissedCallIDs == ["teams-1"])
    }

    @Test(".busy + .none → no facet change (coordinator keeps flow state)")
    func noneWhileBusyKeepsFacet() {
        let out = Reducer.apply(
            activity: .none,
            facet: .busy,
            state: Reducer.State(activeCallInstance: Self.zoom())
        )
        #expect(out.facetChange == .none)
        #expect(!out.shouldClosePopover)
        #expect(out.newState.activeCallInstance == nil)
    }

    // MARK: - settleAfterFlow

    @Test("settleAfterFlow + undismissed active call → prompt AND opens popover")
    func settleWithFreshCallReopensPrompt() {
        let out = Reducer.settleAfterFlow(
            state: Reducer.State(activeCallInstance: Self.zoom())
        )
        #expect(out.facetChange == .toCallDetected(bundleIdentifier: "us.zoom.xos"))
        #expect(out.shouldOpenPopover, "fresh post-flow call surfaces like idle→callDetected")
    }

    @Test("settleAfterFlow + active call already dismissed → idle, no popover")
    func settleWithDismissedCallGoesIdle() {
        let out = Reducer.settleAfterFlow(
            state: Reducer.State(
                activeCallInstance: Self.zoom(),
                dismissedCallIDs: ["zoom-1"]
            )
        )
        #expect(out.facetChange == .toIdle)
        #expect(!out.shouldOpenPopover)
    }

    @Test("settleAfterFlow + no active call → idle, no popover")
    func settleWithNoCallGoesIdle() {
        let out = Reducer.settleAfterFlow(state: Reducer.State())
        #expect(out.facetChange == .toIdle)
        #expect(!out.shouldOpenPopover)
        #expect(!out.shouldClosePopover, "only the prompt closes itself")
    }

    // MARK: - dismissingDetectedCall (Not now button OR countdown expiry)

    @Test("dismissingDetectedCall adds call id, flips to idle, closes popover")
    func dismissPromptAddsCallIDAndGoesIdle() {
        let out = Reducer.dismissingDetectedCall(
            facet: .callDetected(bundleIdentifier: "us.zoom.xos"),
            state: Reducer.State(activeCallInstance: Self.zoom())
        )
        #expect(out.facetChange == .toIdle)
        #expect(out.shouldClosePopover)
        #expect(out.newState.dismissedCallIDs.contains("zoom-1"))
    }

    @Test("dismissingDetectedCall from a non-prompt facet is a no-op")
    func dismissPromptFromIdleIsNoop() {
        let out = Reducer.dismissingDetectedCall(
            facet: .idle,
            state: Reducer.State()
        )
        #expect(out.facetChange == .none)
        #expect(!out.shouldClosePopover)
        #expect(out.newState.dismissedCallIDs.isEmpty)
    }

    // MARK: - startingManually

    @Test("startingManually dismisses the active call so settle does not re-prompt")
    func manualStartSeedsDismissal() {
        let newState = Reducer.startingManually(
            state: Reducer.State(activeCallInstance: Self.zoom())
        )
        #expect(newState.dismissedCallIDs.contains("zoom-1"))
    }

    @Test("startingManually with no active call is a no-op")
    func manualStartWithNoCallIsNoop() {
        let newState = Reducer.startingManually(state: Reducer.State())
        #expect(newState.dismissedCallIDs.isEmpty)
    }

    // MARK: - Headline Issue #37 end-to-end script

    @Test(
        "Issue #37: Zoom starts → auto-open; user closes popover → Not now; same Zoom does not re-prompt; new call does"
    )
    func fullIssueFlow() {
        var state = Reducer.State()

        // 1. Zoom starts while Jyst is idle → prompt + popover.
        let open = Reducer.apply(
            activity: .active(Self.zoom(callID: "zoom-1")),
            facet: .idle,
            state: state
        )
        #expect(open.facetChange == .toCallDetected(bundleIdentifier: "us.zoom.xos"))
        #expect(open.shouldOpenPopover)
        state = open.newState

        // 2. User clicks Not now (or the countdown reaches 0) for
        //    zoom-1.
        let dismiss = Reducer.dismissingDetectedCall(
            facet: .callDetected(bundleIdentifier: "us.zoom.xos"),
            state: state
        )
        #expect(dismiss.facetChange == .toIdle)
        state = dismiss.newState
        #expect(state.dismissedCallIDs.contains("zoom-1"))

        // 3. Monitor re-emits the same zoom-1 (every poll does) —
        //    no prompt, no popover.
        let rePoll = Reducer.apply(
            activity: .active(Self.zoom(callID: "zoom-1")),
            facet: .idle,
            state: state
        )
        #expect(rePoll.facetChange == .none)
        #expect(!rePoll.shouldOpenPopover)
        state = rePoll.newState

        // 4. Zoom call ends; a fresh Teams call starts → prompt re-opens.
        let gone = Reducer.apply(activity: .none, facet: .idle, state: state)
        state = gone.newState
        #expect(state.dismissedCallIDs.isEmpty)

        let fresh = Reducer.apply(
            activity: .active(Self.teams(callID: "teams-99")),
            facet: .idle,
            state: state
        )
        #expect(fresh.facetChange == .toCallDetected(bundleIdentifier: "com.microsoft.teams2"))
        #expect(fresh.shouldOpenPopover)
    }
}
