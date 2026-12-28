import Foundation
import Testing

@testable import JystAudio

@Suite("CallActivityMonitor")
struct CallActivityMonitorTests {
    typealias Monitor = CallActivityMonitor
    typealias Activity = Monitor.CallActivity
    typealias Snapshot = Monitor.AssertionSnapshot

    private static let zoomPID: pid_t = 55758
    private static let teamsPID: pid_t = 3003
    private static let safariPID: pid_t = 1001
    private static let caffeinatePID: pid_t = 6984

    private static let referenceDate = Date(timeIntervalSinceReferenceDate: 800_000_000)

    // Static func (not a `let` closure) because a non-`@Sendable`
    // closure can't live in a `static let` under Swift 6 strict
    // concurrency. The test suite is value-type and the resolver is
    // pure, so this is the cleanest fix.
    private static func supportedBundle(for pid: pid_t) -> String? {
        switch pid {
        case zoomPID: return "us.zoom.xos"
        case teamsPID: return "com.microsoft.teams2"
        case safariPID: return "com.apple.Safari"
        case caffeinatePID: return nil  // kernel-side tools often have no bundle id
        default: return nil
        }
    }

    @Test func emptyAssertionsIsNone() {
        #expect(Monitor.activity(from: [], resolveBundleID: Self.supportedBundle(for:)) == .none)
    }

    @Test func detectsZoom() {
        let snapshots = [
            Snapshot(pid: Self.zoomPID, level: 255, createdAt: Self.referenceDate)
        ]
        guard
            case .active(let instance) = Monitor.activity(
                from: snapshots, resolveBundleID: Self.supportedBundle(for:))
        else {
            Issue.record("expected .active, got .none")
            return
        }
        #expect(instance.bundleIdentifier == "us.zoom.xos")
        #expect(instance.processIdentifier == Self.zoomPID)
        #expect(!instance.callID.isEmpty)
    }

    @Test func detectsTeams() {
        let snapshots = [
            Snapshot(pid: Self.teamsPID, level: 255, createdAt: Self.referenceDate)
        ]
        guard
            case .active(let instance) = Monitor.activity(
                from: snapshots, resolveBundleID: Self.supportedBundle(for:))
        else {
            Issue.record("expected .active")
            return
        }
        #expect(instance.bundleIdentifier == "com.microsoft.teams2")
    }

    @Test func ignoresLevelZero() {
        // Assertions at level 0 are off. Zoom should not be
        // detected when its assertion is parked at zero.
        let snapshots = [
            Snapshot(pid: Self.zoomPID, level: 0, createdAt: Self.referenceDate)
        ]
        #expect(
            Monitor.activity(from: snapshots, resolveBundleID: Self.supportedBundle(for:)) == .none)
    }

    @Test func ignoresUnsupportedBundle() {
        // Safari holding a sleep-prevention assertion is not a call
        // client we handle — the detector must stay silent.
        let snapshots = [
            Snapshot(pid: Self.safariPID, level: 255, createdAt: Self.referenceDate)
        ]
        #expect(
            Monitor.activity(from: snapshots, resolveBundleID: Self.supportedBundle(for:)) == .none)
    }

    @Test func ignoresPIDWithoutBundleID() {
        // `caffeinate` holds `PreventUserIdleSystemSleep` in practice
        // but is a kernel-side tool with no bundle id. The resolver
        // returns nil for such pids; the detector must drop them.
        let snapshots = [
            Snapshot(pid: Self.caffeinatePID, level: 255, createdAt: Self.referenceDate)
        ]
        #expect(
            Monitor.activity(from: snapshots, resolveBundleID: Self.supportedBundle(for:)) == .none)
    }

    @Test func callIDIsStableAcrossRepeatedAssertions() {
        // Same pid + same createdAt across two snapshots (e.g. Zoom
        // holds two assertions with the same start time) → same
        // callID, so the UI doesn't treat two polls as "new call".
        let date = Self.referenceDate
        let single = [Snapshot(pid: Self.zoomPID, level: 255, createdAt: date)]
        let repeated = [
            Snapshot(pid: Self.zoomPID, level: 255, createdAt: date),
            Snapshot(pid: Self.zoomPID, level: 255, createdAt: date),
        ]
        guard
            case .active(let a) = Monitor.activity(
                from: single, resolveBundleID: Self.supportedBundle(for:)),
            case .active(let b) = Monitor.activity(
                from: repeated, resolveBundleID: Self.supportedBundle(for:))
        else {
            Issue.record("expected both to be .active")
            return
        }
        #expect(a.callID == b.callID)
    }

    @Test func callIDChangesWithEarliestCreateDate() {
        // A new call creates a fresh assertion with a later
        // createdAt. The detector picks that up as a new callID so
        // the user re-prompts.
        let first = [
            Snapshot(pid: Self.zoomPID, level: 255, createdAt: Self.referenceDate)
        ]
        let second = [
            Snapshot(
                pid: Self.zoomPID, level: 255,
                createdAt: Self.referenceDate.addingTimeInterval(3_600))
        ]
        guard
            case .active(let a) = Monitor.activity(
                from: first, resolveBundleID: Self.supportedBundle(for:)),
            case .active(let b) = Monitor.activity(
                from: second, resolveBundleID: Self.supportedBundle(for:))
        else {
            Issue.record("expected both to be .active")
            return
        }
        #expect(a.callID != b.callID)
    }

    @Test func picksEarliestCreateDateForOneCall() {
        // A client holds several assertions during one call. The
        // detector uses the EARLIEST createdAt to build callID so
        // the identity is stable even when a secondary assertion is
        // added mid-call (and would otherwise shift the "latest"
        // createdAt forward).
        let early = Self.referenceDate
        let late = Self.referenceDate.addingTimeInterval(30)
        let withEarlyFirst = [
            Snapshot(pid: Self.zoomPID, level: 255, createdAt: early),
            Snapshot(pid: Self.zoomPID, level: 255, createdAt: late),
        ]
        let withLateFirst = [
            Snapshot(pid: Self.zoomPID, level: 255, createdAt: late),
            Snapshot(pid: Self.zoomPID, level: 255, createdAt: early),
        ]
        guard
            case .active(let a) = Monitor.activity(
                from: withEarlyFirst, resolveBundleID: Self.supportedBundle(for:)),
            case .active(let b) = Monitor.activity(
                from: withLateFirst, resolveBundleID: Self.supportedBundle(for:))
        else {
            Issue.record("expected both to be .active")
            return
        }
        #expect(a.callID == b.callID)
    }

    @Test func returnsFirstSupportedPIDInInputOrder() {
        // Mirrors `CallTargetDetector.target(from:)` — when two
        // supported clients both hold assertions, honor the caller's
        // order so the two detectors agree on which client to act on.
        let snapshots = [
            Snapshot(pid: Self.teamsPID, level: 255, createdAt: Self.referenceDate),
            Snapshot(pid: Self.zoomPID, level: 255, createdAt: Self.referenceDate),
        ]
        guard
            case .active(let instance) = Monitor.activity(
                from: snapshots, resolveBundleID: Self.supportedBundle(for:))
        else {
            Issue.record("expected .active")
            return
        }
        #expect(instance.processIdentifier == Self.teamsPID)
    }

    @Test func orderedPutsPidOrderFirstThenUnknownsStably() {
        // Pins the NSWorkspace-tiebreak helper that `liveStream`
        // uses before handing snapshots to the pure core. Without
        // this, a user with simultaneous Zoom and Teams calls
        // could see the UI detector and the Lane B tap pick
        // different clients because `IOPMCopyAssertionsByProcess`
        // returns an unordered NSDictionary.
        let s1 = Snapshot(pid: 10, level: 255, createdAt: Self.referenceDate)
        let s2 = Snapshot(pid: 20, level: 255, createdAt: Self.referenceDate)
        let s3 = Snapshot(pid: 30, level: 255, createdAt: Self.referenceDate)
        let s4 = Snapshot(pid: 40, level: 255, createdAt: Self.referenceDate)
        // Workspace sees 30, then 20, then 10. 40 is not in the
        // workspace list (e.g. kernel-side process).
        let ordered = CallActivityMonitor.ordered(
            [s1, s2, s3, s4], by: [30, 20, 10])
        #expect(ordered.map(\.pid) == [30, 20, 10, 40])
    }

    @Test func mixedAssertionsPickOnlyTheSupportedOne() {
        // The dict in production contains lots of system-tool
        // assertions. The bundle allowlist does all the filtering —
        // this test pins that a crowded input still lands on Zoom.
        let snapshots = [
            Snapshot(pid: Self.caffeinatePID, level: 255, createdAt: Self.referenceDate),
            Snapshot(pid: Self.safariPID, level: 255, createdAt: Self.referenceDate),
            Snapshot(pid: Self.zoomPID, level: 255, createdAt: Self.referenceDate),
            Snapshot(pid: Self.safariPID, level: 255, createdAt: Self.referenceDate),
        ]
        guard
            case .active(let instance) = Monitor.activity(
                from: snapshots, resolveBundleID: Self.supportedBundle(for:))
        else {
            Issue.record("expected .active")
            return
        }
        #expect(instance.processIdentifier == Self.zoomPID)
    }
}
