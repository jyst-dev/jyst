import AppKit
import Foundation

/// Finds the process `SystemAudioRecorder` should tap for Lane B.
///
/// Phase 2a is manual-start only: the user clicks Start, we scan the
/// currently running applications, and tap a native Zoom or Teams
/// process if one is up. No power-assertion check yet (that gates the
/// Phase 2b auto-prompt-to-record flow); if Zoom is launched but no
/// call is active, we tap its silent output and SPEC §6.3's
/// "Nothing recorded" path trims the empty capture on the back end.
///
/// SPEC §2 restricts v0.1.0 to native Zoom and native Microsoft Teams.
/// Browser calls, Slack, FaceTime, Discord, WhatsApp — all deferred.
///
/// The target carries the app's `bundleURL` so the recorder can
/// enumerate every PID under that bundle — Zoom's main shell delegates
/// call audio to a `caphost` helper under `Contents/Frameworks/`, and
/// Teams 2.x (Electron) runs call audio in a utility helper under the
/// Teams bundle. A single-PID tap on the shell captures silence in
/// both cases; the fix is to tap the whole bundle tree.
public enum CallTargetDetector {
    /// Bundle IDs we recognize as a supported call client. Kept
    /// private so the scan logic is the only caller: callers that
    /// want to know whether a specific PID is supported go through
    /// `target(from:)` with a one-element input, or through
    /// `isSupportedBundleID(_:)` for the pure yes/no check.
    private static let supportedBundleIDs: Set<String> = [
        "us.zoom.xos",  // native Zoom
        "com.microsoft.teams2",  // new Microsoft Teams
    ]

    /// Whether `bundleID` names a supported call client. Exposed for
    /// `CallActivityMonitor`, which filters IOPM-asserting PIDs down
    /// to Zoom/Teams: a single source of truth for "which apps does
    /// Jyst know how to handle" that both detectors consume.
    public static func isSupportedBundleID(_ bundleID: String) -> Bool {
        supportedBundleIDs.contains(bundleID)
    }

    /// Lightweight projection of `NSRunningApplication` — the three
    /// fields this detector reads. A struct is easier to construct
    /// in tests than an `NSRunningApplication`.
    public struct RunningApp: Sendable, Equatable {
        public let bundleIdentifier: String?
        public let bundleURL: URL?
        public let processIdentifier: pid_t
        public init(
            bundleIdentifier: String?,
            bundleURL: URL?,
            processIdentifier: pid_t
        ) {
            self.bundleIdentifier = bundleIdentifier
            self.bundleURL = bundleURL
            self.processIdentifier = processIdentifier
        }
    }

    /// The call client the recorder should tap. Carries `bundleURL`
    /// so `SystemAudioRecorder` can enumerate the full process tree
    /// under that bundle at start time — the main-shell PID alone is
    /// not enough for Zoom (caphost helper) or Teams 2.x (Electron
    /// utility helper). The `bundleIdentifier` is kept for log lines
    /// and for the tiny bit of Chromium-vs-native filtering the
    /// recorder will do later; today both supported apps go through
    /// `ChromiumHelperFilter.tapSelection`, which is a no-op for
    /// native apps.
    public struct Target: Sendable, Equatable {
        public let processIdentifier: pid_t
        public let bundleIdentifier: String
        public let bundleURL: URL
        public init(
            processIdentifier: pid_t,
            bundleIdentifier: String,
            bundleURL: URL
        ) {
            self.processIdentifier = processIdentifier
            self.bundleIdentifier = bundleIdentifier
            self.bundleURL = bundleURL
        }
    }

    /// Pure core: pick the first supported app in the given list.
    /// `target(from:)` honors the caller's order. Production callers
    /// pass what `NSWorkspace.runningApplications` returns, whose
    /// order Apple does not specify — the Phase 2a scope assumes at
    /// most one call client is running at a time, so this does not
    /// matter in practice yet. A deterministic tiebreak lands with
    /// the Phase 2b auto-detection prompt (SPEC §6.2) if we have to
    /// disambiguate between two running clients.
    ///
    /// Apps missing a `bundleURL` are skipped — the recorder needs
    /// the bundle root to enumerate the process tree, and a running
    /// app without a URL (sandboxed system service, LaunchServices
    /// quirk) has no tree we can walk.
    public static func target(from apps: [RunningApp]) -> Target? {
        for app in apps {
            guard let bundleID = app.bundleIdentifier,
                supportedBundleIDs.contains(bundleID),
                let bundleURL = app.bundleURL
            else { continue }
            return Target(
                processIdentifier: app.processIdentifier,
                bundleIdentifier: bundleID,
                bundleURL: bundleURL
            )
        }
        return nil
    }

    /// Live wrapper: snapshot `NSWorkspace.shared.runningApplications`
    /// and run the pure core. Main-actor-isolated because
    /// `NSWorkspace` is.
    @MainActor
    public static func current() -> Target? {
        let apps = NSWorkspace.shared.runningApplications.map {
            RunningApp(
                bundleIdentifier: $0.bundleIdentifier,
                bundleURL: $0.bundleURL,
                processIdentifier: $0.processIdentifier
            )
        }
        return target(from: apps)
    }
}
