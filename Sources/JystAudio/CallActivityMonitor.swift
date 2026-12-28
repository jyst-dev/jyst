import AppKit
import Foundation
import IOKit.pwr_mgt

/// Watches macOS power assertions to tell when a supported call client
/// (native Zoom, new Teams) is actually in a call — not just launched.
///
/// Phase 2b SPEC §6.2: call detection with no Screen Recording /
/// Accessibility permission. `IOPMCopyAssertionsByProcess` surfaces
/// the assertions the call app holds while in a meeting; filtering to
/// the supported bundle IDs rules out unrelated apps that also hold
/// sleep-prevention assertions (e.g. `caffeinate`).
///
/// Detection rule (locked after a live spike on zoom.us/test):
///   - Any assertion with `kIOPMAssertionLevelKey == 255` held by a
///     PID whose bundle id is in `CallTargetDetector`'s allowlist.
///   - Type-agnostic by design. Zoom in a call holds exactly one
///     assertion — `NoDisplaySleepAssertion` — not the
///     `PreventUserIdle*` the API docs would suggest. Covering all
///     types keeps the rule robust across Zoom/Teams versions and
///     across new supported clients without a per-type spike.
///   - When several supported clients hold assertions at once, honor
///     the input order the `NSRunningApplication` snapshot produces —
///     matches `CallTargetDetector.target(from:)`'s behavior and
///     keeps the two detectors consistent.
public enum CallActivityMonitor {
    /// The audio-focus state of the host machine, as far as this
    /// detector can tell.
    public enum CallActivity: Sendable, Equatable {
        case none
        case active(Instance)

        /// The specific call the detector picked. `callID` is stable
        /// for the duration of one call so the UI layer can tell
        /// "same call, re-poll" from "new call, re-prompt": a user
        /// who clicked Not now on a call must not be re-prompted
        /// until that call actually ends and a new one begins.
        public struct Instance: Sendable, Equatable, Hashable {
            public let bundleIdentifier: String
            public let processIdentifier: pid_t
            /// Opaque per-call identity derived from `pid` + the
            /// earliest assertion `createdAt` on that pid. A Zoom
            /// crash-and-restart mid-meeting creates a new pid, so
            /// the user does get re-prompted — which is the
            /// intended "that was a different call" behavior.
            public let callID: String

            public init(
                bundleIdentifier: String,
                processIdentifier: pid_t,
                callID: String
            ) {
                self.bundleIdentifier = bundleIdentifier
                self.processIdentifier = processIdentifier
                self.callID = callID
            }
        }
    }

    /// Lightweight projection of one row from
    /// `IOPMCopyAssertionsByProcess`. A struct (not a raw CFDictionary)
    /// so the pure core can be driven from unit tests without touching
    /// IOKit.
    public struct AssertionSnapshot: Sendable, Equatable {
        public let pid: pid_t
        public let level: Int
        public let createdAt: Date
        public init(pid: pid_t, level: Int, createdAt: Date) {
            self.pid = pid
            self.level = level
            self.createdAt = createdAt
        }
    }

    /// Pure core: pick the current call activity from a snapshot of
    /// power assertions plus a bundle-id resolver.
    ///
    /// The resolver is injected so tests can stub `NSRunningApplication`
    /// lookups. Live callers pass `liveBundleID(for:)`.
    ///
    /// Returns the first supported-bundle PID that holds a level-255
    /// assertion. "First" is the pid order the caller passes in, which
    /// mirrors `NSWorkspace.runningApplications` ordering in prod — so
    /// the active-tiebreak rule matches `CallTargetDetector.target(from:)`.
    public static func activity(
        from assertions: [AssertionSnapshot],
        resolveBundleID: (pid_t) -> String?
    ) -> CallActivity {
        // Earliest assertion per pid, so the callID is stable across
        // polls even when an app adds/removes secondary assertions
        // mid-call.
        var earliestByPID: [pid_t: Date] = [:]
        // Preserve first-seen pid order for the active-tiebreak rule.
        var pidOrder: [pid_t] = []
        for snapshot in assertions {
            guard snapshot.level == 255 else { continue }
            if earliestByPID[snapshot.pid] == nil {
                pidOrder.append(snapshot.pid)
                earliestByPID[snapshot.pid] = snapshot.createdAt
            } else if let current = earliestByPID[snapshot.pid],
                snapshot.createdAt < current
            {
                earliestByPID[snapshot.pid] = snapshot.createdAt
            }
        }

        for pid in pidOrder {
            guard let bundleID = resolveBundleID(pid),
                CallTargetDetector.isSupportedBundleID(bundleID),
                let createdAt = earliestByPID[pid]
            else { continue }
            let instance = CallActivity.Instance(
                bundleIdentifier: bundleID,
                processIdentifier: pid,
                callID: Self.callID(pid: pid, createdAt: createdAt)
            )
            return .active(instance)
        }
        return .none
    }

    /// Raw CFString keys from `IOPMAssertion` dictionaries returned
    /// by `IOPMCopyAssertionsByProcess`. The Swift IOKit overlay on
    /// macOS 14.2+ re-exports a handful (`kIOPMAssertionLevelKey`
    /// included), but not the start-time key — and a live probe on
    /// 26.7.3 showed the actual CFString in the dict is
    /// `AssertStartWhen`, not the `AssertCreateDate` Apple's
    /// headers name. Hardcode both as string literals so the file
    /// does not rely on an overlay re-export and a future reader
    /// can grep for the keys that actually appear in the dict.
    private static let levelKey = "AssertLevel"
    private static let startWhenKey = "AssertStartWhen"

    /// Live snapshot of every per-pid assertion the kernel reports.
    /// Returns an empty list if `IOPMCopyAssertionsByProcess` fails —
    /// callers treat that the same as "no calls," which is the right
    /// fallback when the IOKit dict is briefly unavailable (sandboxed
    /// contexts, transient failures).
    public static func liveSnapshots() -> [AssertionSnapshot] {
        var dict: Unmanaged<CFDictionary>?
        let status = IOPMCopyAssertionsByProcess(&dict)
        guard status == kIOReturnSuccess,
            let cfDict = dict?.takeRetainedValue() as NSDictionary?
        else {
            return []
        }
        var snapshots: [AssertionSnapshot] = []
        for (rawKey, rawValue) in cfDict {
            guard let pidNumber = rawKey as? NSNumber,
                let entries = rawValue as? [[String: Any]]
            else { continue }
            let pid = pid_t(pidNumber.int32Value)
            for entry in entries {
                let level = (entry[Self.levelKey] as? Int) ?? 0
                let createdAt = (entry[Self.startWhenKey] as? Date) ?? .distantPast
                snapshots.append(
                    AssertionSnapshot(pid: pid, level: level, createdAt: createdAt))
            }
        }
        return snapshots
    }

    /// Live bundle-id lookup for one pid. Main-actor-isolated because
    /// `NSRunningApplication` is. The pure core takes any closure, so
    /// tests substitute a stub without crossing the main actor.
    @MainActor
    public static func liveBundleID(for pid: pid_t) -> String? {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }

    /// Live stream of activity transitions, polled every
    /// `pollInterval` seconds. Emits only on real transitions: a
    /// `.none → .none` or `.active(x) → .active(x)` tick is swallowed,
    /// so a consumer that updates UI state on every yield does not
    /// spam re-renders. Terminates when the consuming task is
    /// cancelled.
    ///
    /// `.active(a) → .active(b)` with a different `Instance` still
    /// emits — a new callID means a new call and the UI should
    /// re-prompt.
    ///
    /// Snapshots are reordered by
    /// `NSWorkspace.shared.runningApplications` pid order before the
    /// pure core picks a winner. This matches
    /// `CallTargetDetector.target(from:)`'s tiebreak, so a user with
    /// simultaneous Zoom and Teams calls gets the SAME winner from
    /// both detectors; without this, the NSDictionary returned by
    /// `IOPMCopyAssertionsByProcess` is iterated in unspecified
    /// order and the two detectors could disagree.
    @MainActor
    public static func liveStream(
        pollInterval: TimeInterval = 2.0
    ) -> AsyncStream<CallActivity> {
        AsyncStream { continuation in
            let task = Task { @MainActor in
                var last: CallActivity = .none
                continuation.yield(last)  // seed the stream so a late subscriber sees a value
                while !Task.isCancelled {
                    let snapshots = Self.liveSnapshots()
                    let ordered = Self.ordered(
                        snapshots,
                        by: NSWorkspace.shared.runningApplications.map(\.processIdentifier)
                    )
                    let current = Self.activity(
                        from: ordered,
                        resolveBundleID: { Self.liveBundleID(for: $0) }
                    )
                    if current != last {
                        continuation.yield(current)
                        last = current
                    }
                    try? await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Returns `snapshots` reordered so entries whose pid appears in
    /// `pidOrder` come first in that order. Entries whose pid is not
    /// in `pidOrder` keep their original relative order at the tail
    /// — they would be dropped by the bundle-id filter anyway.
    /// Exposed `internal` so a test can pin this reordering without
    /// touching `NSWorkspace`.
    static func ordered(_ snapshots: [AssertionSnapshot], by pidOrder: [pid_t])
        -> [AssertionSnapshot]
    {
        let index = Dictionary(
            uniqueKeysWithValues: pidOrder.enumerated().map { ($1, $0) })
        return snapshots.enumerated().sorted {
            let aKnown = index[$0.element.pid]
            let bKnown = index[$1.element.pid]
            switch (aKnown, bKnown) {
            case (let a?, let b?): return a < b
            case (nil, nil): return $0.offset < $1.offset  // stable among unknowns
            case (_?, nil): return true
            case (nil, _?): return false
            }
        }.map(\.element)
    }

    /// Opaque callID: pid + earliest assertion createdAt, hashed into
    /// a short hex string. Stable across polls as long as both inputs
    /// stay the same; changes the moment the kernel reassigns the pid
    /// or the app drops and re-acquires its assertion (i.e. a new
    /// call). Not required to be cryptographically secure — this is
    /// just a de-duplication key for the "Not now" dismissal set.
    private static func callID(pid: pid_t, createdAt: Date) -> String {
        // `String(hashValue)` is per-run-salt-sensitive, which is
        // fine because callID never leaves process memory.
        let combined = "\(pid)-\(createdAt.timeIntervalSince1970)"
        return String(combined.hashValue, radix: 16, uppercase: false)
    }
}
