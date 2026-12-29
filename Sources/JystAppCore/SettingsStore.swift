// Typed, observable facade over `UserDefaults` for the Settings
// window (SPEC §10.9, Issue #46).
//
// SPEC §10.9 locks "changes apply immediately; there is no Save
// button". Every control in `SettingsView` binds directly to one of
// these properties, so a write goes to disk the moment the user
// flips a switch. Non-UI consumers (`RecordingCoordinator`, the mic
// engine) read these at the start of the next relevant action
// rather than mid-flight — the SPEC also locks "during a recording,
// a new microphone or silence setting applies from the next
// recording".
//
// `@Observable` wires SwiftUI's re-render path; the backing store
// is `UserDefaults.standard` by default, injectable for tests.
//
// Keys that predate this store (`notesFolder`,
// `dev.jyst.callDetectedTimeoutSeconds`) keep their names so a user
// upgrading from a pre-Settings build keeps their chosen folder /
// timeout.

import Foundation
import Observation

@MainActor
@Observable
public final class SettingsStore {
    /// UserDefaults keys. Public so test fixtures and migrations can
    /// touch them directly without hard-coding strings; production
    /// code should go through the typed properties below.
    public enum Key {
        public static let micDeviceUID = "dev.jyst.micDeviceUID"
        public static let startAutomaticallyOnCall = "dev.jyst.startAutomaticallyOnCall"
        public static let stopAfterSilenceSeconds = "dev.jyst.stopAfterSilenceSeconds"
        /// Pre-SettingsStore key; see `NotesDirectory.configuredPathKey`.
        public static let notesFolder = "notesFolder"
        /// Pre-SettingsStore key; see `RecordingCoordinator`'s
        /// `callDetectedTimeoutDefaultsKey`.
        public static let callDetectedTimeoutSeconds = "dev.jyst.callDetectedTimeoutSeconds"
        /// Persisted outcome of the last Lane B start attempt. Values
        /// are `PermissionDiagnostics.SARLastOutcome` raw strings
        /// (`"allowed"` / `"denied"`); absent means "never tried".
        /// SAR has no pre-query TCC API, so this is the only way
        /// Settings can surface a status without actually starting a
        /// recording to find out.
        public static let lastKnownSARStatus = "dev.jyst.lastKnownSARStatus"
    }

    public static let defaultStopAfterSilenceSeconds = 60
    /// Menu options for "Stop after silence" per SPEC §10.9. Kept
    /// here so the UI picker and the storage clamp agree.
    public static let stopAfterSilenceChoices: [Int] = [30, 60, 120, 300]

    /// Clamp range for `callDetectedTimeoutSeconds` — a typo in
    /// `defaults write` should not produce an unusable prompt.
    public static let callDetectedTimeoutRange: ClosedRange<Int> = 5...300
    public static let defaultCallDetectedTimeoutSeconds = 30

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: - Recording ▸ Microphone

    /// CoreAudio UID of the preferred input device, or `nil` to use
    /// the system default. Stored as a UID (not display name) so a
    /// device rename does not silently repoint the setting.
    public var micDeviceUID: String? {
        get {
            access(keyPath: \.micDeviceUID)
            let raw = defaults.string(forKey: Key.micDeviceUID)
            return (raw?.isEmpty ?? true) ? nil : raw
        }
        set {
            withMutation(keyPath: \.micDeviceUID) {
                if let uid = newValue, !uid.isEmpty {
                    defaults.set(uid, forKey: Key.micDeviceUID)
                } else {
                    defaults.removeObject(forKey: Key.micDeviceUID)
                }
            }
        }
    }

    // MARK: - Recording ▸ Start automatically on call

    public var startAutomaticallyOnCall: Bool {
        get {
            access(keyPath: \.startAutomaticallyOnCall)
            return defaults.bool(forKey: Key.startAutomaticallyOnCall)
        }
        set {
            withMutation(keyPath: \.startAutomaticallyOnCall) {
                defaults.set(newValue, forKey: Key.startAutomaticallyOnCall)
            }
        }
    }

    // MARK: - Recording ▸ Stop after silence

    /// Seconds of dual-lane silence before the active session
    /// auto-stops (SPEC §6.3). Writes outside
    /// `stopAfterSilenceChoices` are clamped to the nearest valid
    /// option so a hand-edited `defaults write` cannot produce a
    /// surprising cadence.
    public var stopAfterSilenceSeconds: Int {
        get {
            access(keyPath: \.stopAfterSilenceSeconds)
            let raw = defaults.integer(forKey: Key.stopAfterSilenceSeconds)
            guard raw > 0 else { return Self.defaultStopAfterSilenceSeconds }
            return Self.nearestStopAfterSilenceChoice(to: raw)
        }
        set {
            withMutation(keyPath: \.stopAfterSilenceSeconds) {
                defaults.set(
                    Self.nearestStopAfterSilenceChoice(to: newValue),
                    forKey: Key.stopAfterSilenceSeconds)
            }
        }
    }

    /// Returns the `stopAfterSilenceChoices` option closest to
    /// `seconds`. Ties go to the smaller value (users are better
    /// served by a tighter stop than a looser one if the write was
    /// off).
    public static func nearestStopAfterSilenceChoice(to seconds: Int) -> Int {
        stopAfterSilenceChoices.min(by: {
            let da = abs($0 - seconds)
            let db = abs($1 - seconds)
            return da == db ? $0 < $1 : da < db
        }) ?? defaultStopAfterSilenceSeconds
    }

    // MARK: - Notes and audio ▸ Save notes in

    /// Absolute path the user chose in the Settings window, or `nil`
    /// to fall back to `NotesDirectory.defaultPath()`. The resolver
    /// lives in `JystCore.NotesDirectory`; this is the write side.
    public var notesFolderPath: String? {
        get {
            access(keyPath: \.notesFolderPath)
            let raw = defaults.string(forKey: Key.notesFolder)
            return (raw?.isEmpty ?? true) ? nil : raw
        }
        set {
            withMutation(keyPath: \.notesFolderPath) {
                if let path = newValue, !path.isEmpty {
                    defaults.set(path, forKey: Key.notesFolder)
                } else {
                    defaults.removeObject(forKey: Key.notesFolder)
                }
            }
        }
    }

    // MARK: - Permissions ▸ System Audio Recording (read/write)

    /// Last known SAR outcome (see `Key.lastKnownSARStatus`). Read by
    /// `PermissionDiagnostics.sarStatus(fromLastOutcome:)` for the
    /// Settings UI; written by `RecordingCoordinator` whenever a
    /// Lane B start succeeds or throws `systemAudioRecordingDenied`.
    public var lastKnownSARStatus: PermissionDiagnostics.SARLastOutcome? {
        get {
            access(keyPath: \.lastKnownSARStatus)
            guard let raw = defaults.string(forKey: Key.lastKnownSARStatus) else { return nil }
            return PermissionDiagnostics.SARLastOutcome(rawValue: raw)
        }
        set {
            withMutation(keyPath: \.lastKnownSARStatus) {
                if let value = newValue {
                    defaults.set(value.rawValue, forKey: Key.lastKnownSARStatus)
                } else {
                    defaults.removeObject(forKey: Key.lastKnownSARStatus)
                }
            }
        }
    }

    // MARK: - Call-detected countdown (not exposed in Settings UI)

    /// The `(Nn s)` countdown from SPEC §10.5. Read by
    /// `RecordingCoordinator` at prompt time. Not exposed in the
    /// v0.1.0 Settings UI — kept here so the coordinator has one
    /// place to read persisted knobs from.
    public var callDetectedTimeoutSeconds: Int {
        get {
            access(keyPath: \.callDetectedTimeoutSeconds)
            let raw = defaults.integer(forKey: Key.callDetectedTimeoutSeconds)
            guard raw > 0 else { return Self.defaultCallDetectedTimeoutSeconds }
            return min(
                max(raw, Self.callDetectedTimeoutRange.lowerBound),
                Self.callDetectedTimeoutRange.upperBound)
        }
        set {
            withMutation(keyPath: \.callDetectedTimeoutSeconds) {
                let clamped = min(
                    max(newValue, Self.callDetectedTimeoutRange.lowerBound),
                    Self.callDetectedTimeoutRange.upperBound)
                defaults.set(clamped, forKey: Key.callDetectedTimeoutSeconds)
            }
        }
    }
}
