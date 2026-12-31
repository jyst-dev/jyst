// Pure state-machine reducer for the call-detection facet of the
// menu-bar popover.
//
// Extracted out of `RecordingCoordinator` so the "should the popover
// auto-open?" logic (SPEC §10.5, Issue #37) can be exercised as a plain
// SwiftPM unit test — `RecordingCoordinator` itself lives in
// `Sources/JystApp/`, which is Xcode-only per CLAUDE.md and not
// reachable from `swift test`. Lives in JystAppCore because this is
// UI state-machine logic; CLAUDE.md "Module boundaries" asks JystAudio
// to stay free of UI concerns. The reducer is intentionally value-type
// and side-effect-free; the coordinator owns the UI state and the
// popover callback and dispatches to this reducer.
//
// The reducer tracks a collapsed view of `RecordingCoordinator.UIState`
// — `CurrentFacet` — because the full enum pulls in Session, download
// progress, and other fields that are not call-detection concerns. The
// coordinator maps its real UIState down to a facet before calling in.

import Foundation
import JystAudio

public enum CallDetectionReducer {
    /// The call-detection-relevant projection of the coordinator's
    /// UIState. Everything that is not `.idle` or `.callDetected` in
    /// the full UIState collapses to `.busy` here — the reducer never
    /// drives a transition into those states, it only decides whether
    /// an incoming event should pull the UI back out of them.
    public enum CurrentFacet: Sendable, Equatable {
        case idle
        case callDetected(bundleIdentifier: String)
        case busy
    }

    /// Call-detection carry-state owned by the reducer. The
    /// coordinator mirrors it; every reducer method returns the new
    /// value as part of its transition.
    public struct State: Sendable, Equatable {
        public var activeCallInstance: CallActivityMonitor.CallActivity.Instance?
        public var dismissedCallIDs: Set<String>

        public init(
            activeCallInstance: CallActivityMonitor.CallActivity.Instance? = nil,
            dismissedCallIDs: Set<String> = []
        ) {
            self.activeCallInstance = activeCallInstance
            self.dismissedCallIDs = dismissedCallIDs
        }
    }

    /// What the coordinator should do about its full UIState.
    public enum FacetChange: Sendable, Equatable {
        /// Keep the current UIState — the coordinator is either mid-
        /// flow (`.busy`) or the facet matches already.
        case none
        /// Flip UIState to `.idle`. Used after a Not-now, after the
        /// monitor drops to `.none`, and after a flow settles with no
        /// active call.
        case toIdle
        /// Flip UIState to `.callDetected(bundleIdentifier:)`. Used on
        /// a fresh active call and after a flow settles with an
        /// undismissed active call.
        case toCallDetected(bundleIdentifier: String)
    }

    public struct Transition: Sendable, Equatable {
        public var facetChange: FacetChange
        public var newState: State
        /// Signal to `AppDelegate` that the popover should be opened
        /// if it is not already visible. Set only on fresh entry to
        /// `.callDetected` from a non-`.callDetected` facet — an
        /// A→B bundle flip does NOT re-open the popover because the
        /// user has had a chance to act on the prompt already.
        public var shouldOpenPopover: Bool
        /// Signal that the popover should be closed. Set whenever the
        /// prompt goes away without a recording: Not now, countdown
        /// expiry, or the call ending. Outside clicks do not close
        /// the prompt (SPEC §10.5), so without this the Idle menu
        /// would be left floating over the user's other windows.
        public var shouldClosePopover: Bool

        public init(
            facetChange: FacetChange, newState: State, shouldOpenPopover: Bool,
            shouldClosePopover: Bool = false
        ) {
            self.facetChange = facetChange
            self.newState = newState
            self.shouldOpenPopover = shouldOpenPopover
            self.shouldClosePopover = shouldClosePopover
        }
    }

    // MARK: - Transitions

    /// Fold a `CallActivityMonitor.CallActivity` into the facet.
    /// SPEC §10.5: a fresh `.active` under `.idle` promotes to the
    /// prompt AND opens the popover. An A→B flip stays on the prompt
    /// but does NOT re-open. `.none` clears dismissals and returns
    /// to idle only if we were on the prompt — a mid-flow `.none`
    /// just clears the carry-state.
    public static func apply(
        activity: CallActivityMonitor.CallActivity,
        facet: CurrentFacet,
        state: State
    ) -> Transition {
        switch activity {
        case .active(let instance):
            var newState = state
            newState.activeCallInstance = instance

            guard !state.dismissedCallIDs.contains(instance.callID) else {
                // The prompted call ended while an earlier, dismissed
                // call is still going. The prompt is about a call that
                // is gone, so it closes like any other ended call.
                if case .callDetected = facet {
                    return Transition(
                        facetChange: .toIdle, newState: newState, shouldOpenPopover: false,
                        shouldClosePopover: true)
                }
                return Transition(
                    facetChange: .none, newState: newState, shouldOpenPopover: false)
            }

            switch facet {
            case .idle:
                return Transition(
                    facetChange: .toCallDetected(bundleIdentifier: instance.bundleIdentifier),
                    newState: newState,
                    shouldOpenPopover: true
                )
            case .callDetected:
                return Transition(
                    facetChange: .toCallDetected(bundleIdentifier: instance.bundleIdentifier),
                    newState: newState,
                    shouldOpenPopover: false
                )
            case .busy:
                return Transition(
                    facetChange: .none, newState: newState, shouldOpenPopover: false)
            }

        case .none:
            var newState = state
            newState.activeCallInstance = nil
            newState.dismissedCallIDs.removeAll()

            if case .callDetected = facet {
                return Transition(
                    facetChange: .toIdle, newState: newState, shouldOpenPopover: false,
                    shouldClosePopover: true)
            }
            return Transition(
                facetChange: .none, newState: newState, shouldOpenPopover: false)
        }
    }

    /// Coordinator finished a flow (stop → transcribe, discard,
    /// dismiss-error). If a supported call is still active and
    /// undismissed, re-enter `.callDetected` AND re-open the popover
    /// — a brand new call that started while the user was busy with
    /// the previous one gets the same surfacing the fresh idle→
    /// prompt transition does.
    public static func settleAfterFlow(state: State) -> Transition {
        if let instance = state.activeCallInstance,
            !state.dismissedCallIDs.contains(instance.callID)
        {
            return Transition(
                facetChange: .toCallDetected(bundleIdentifier: instance.bundleIdentifier),
                newState: state,
                shouldOpenPopover: true
            )
        }
        return Transition(facetChange: .toIdle, newState: state, shouldOpenPopover: false)
    }

    /// User clicked **Not now** on the prompt, or its countdown
    /// reached 0 (SPEC §10.5). Adds the active call id to the
    /// dismissal set, returns to idle, and closes the popover.
    /// Closing the popover by hand is not a dismissal and never
    /// reaches this reducer.
    public static func dismissingDetectedCall(
        facet: CurrentFacet, state: State
    ) -> Transition {
        guard case .callDetected = facet else {
            return Transition(facetChange: .none, newState: state, shouldOpenPopover: false)
        }
        var newState = state
        if let instance = state.activeCallInstance {
            newState.dismissedCallIDs.insert(instance.callID)
        }
        return Transition(
            facetChange: .toIdle, newState: newState, shouldOpenPopover: false,
            shouldClosePopover: true)
    }

    /// User clicked **Start recording** manually with no detected
    /// call — or clicked **Record** on the prompt. Mark the current
    /// active call (if any) as dismissed so the end-of-flow settle
    /// does not immediately re-prompt for the meeting the user just
    /// finished recording.
    public static func startingManually(state: State) -> State {
        var newState = state
        if let instance = state.activeCallInstance {
            newState.dismissedCallIDs.insert(instance.callID)
        }
        return newState
    }
}
