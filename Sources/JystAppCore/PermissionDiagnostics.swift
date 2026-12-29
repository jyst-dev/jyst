// Permission-status reducer for the Settings window's Permissions
// section (SPEC §10.9, Issue #46).
//
// Reduces Microphone (TCC pre-queryable) and System Audio Recording
// (no pre-query API — we record the result of the last Lane B
// attempt) into the three-state table the Settings row renders:
// Allowed / Not allowed / Not checked yet.
//
// The fourth state from SPEC §10.9 — "No sound arriving" — requires
// a per-lane signal monitor and is intentionally out of scope for
// this PR. It lands with the amber-lane PR together with the full
// SPEC §6.4 health model.

import Foundation

public enum PermissionDiagnostics {
    public enum Status: Sendable, Equatable {
        /// Granted at the OS level (and for Lane B, the last recording
        /// attempt started without throwing `systemAudioRecordingDenied`).
        case allowed
        /// Denied at the OS level, or the last Lane B attempt threw
        /// `systemAudioRecordingDenied`. Settings shows "Open System
        /// Settings" as the recovery action.
        case notAllowed
        /// macOS has not reported a decision yet. For Microphone this
        /// is TCC's `notDetermined`; for SAR it means no Lane B
        /// recording has been attempted since the user installed Jyst.
        /// SPEC §10.9 bans guessing "Allowed" in this state.
        case notCheckedYet
    }

    /// Microphone status — a direct projection of `AVCaptureDevice
    /// .authorizationStatus(for: .audio)`. Called by the view as:
    /// `PermissionDiagnostics.micStatus(fromAuthorizationStatus: raw)`.
    public enum MicAuthorizationStatus: Sendable, Equatable {
        case notDetermined
        case denied
        case authorized
    }

    public static func micStatus(fromAuthorizationStatus raw: MicAuthorizationStatus) -> Status {
        switch raw {
        case .notDetermined: return .notCheckedYet
        case .denied: return .notAllowed
        case .authorized: return .allowed
        }
    }

    /// System Audio Recording status — derived from the last Lane B
    /// start outcome, persisted so the setting survives a relaunch.
    /// No value → never attempted → `.notCheckedYet`.
    public enum SARLastOutcome: String, Sendable, Equatable {
        case allowed
        case denied
    }

    public static func sarStatus(fromLastOutcome outcome: SARLastOutcome?) -> Status {
        switch outcome {
        case .some(.allowed): return .allowed
        case .some(.denied): return .notAllowed
        case .none: return .notCheckedYet
        }
    }
}
