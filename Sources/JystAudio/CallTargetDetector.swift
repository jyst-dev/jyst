import AppKit
import Foundation

/// Finds the PID `SystemAudioRecorder` should tap for Lane B.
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
public enum CallTargetDetector {
    /// Bundle IDs we recognize as a supported call client. Kept
    /// private so the scan logic is the only caller: callers that
    /// want to know whether a specific PID is supported go through
    /// `target(from:)` with a one-element input.
    private static let supportedBundleIDs: Set<String> = [
        "us.zoom.xos",  // native Zoom
        "com.microsoft.teams2",  // new Microsoft Teams
    ]

    /// Lightweight projection of `NSRunningApplication` — the two
    /// fields this detector reads. A struct is easier to construct
    /// in tests than an `NSRunningApplication`.
    public struct RunningApp: Sendable, Equatable {
        public let bundleIdentifier: String?
        public let processIdentifier: pid_t
        public init(bundleIdentifier: String?, processIdentifier: pid_t) {
            self.bundleIdentifier = bundleIdentifier
            self.processIdentifier = processIdentifier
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
    public static func target(from apps: [RunningApp]) -> pid_t? {
        for app in apps {
            guard let bundleID = app.bundleIdentifier else { continue }
            if supportedBundleIDs.contains(bundleID) {
                return app.processIdentifier
            }
        }
        return nil
    }

    /// Live wrapper: snapshot `NSWorkspace.shared.runningApplications`
    /// and run the pure core. Main-actor-isolated because
    /// `NSWorkspace` is.
    @MainActor
    public static func current() -> pid_t? {
        let apps = NSWorkspace.shared.runningApplications.map {
            RunningApp(
                bundleIdentifier: $0.bundleIdentifier,
                processIdentifier: $0.processIdentifier
            )
        }
        return target(from: apps)
    }
}
