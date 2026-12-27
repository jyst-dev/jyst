import Testing

@testable import JystAudio

@Suite("CallTargetDetector")
struct CallTargetDetectorTests {
    typealias RunningApp = CallTargetDetector.RunningApp

    @Test func returnsNilWhenNoAppsRunning() {
        #expect(CallTargetDetector.target(from: []) == nil)
    }

    @Test func returnsNilForUnsupportedBundles() {
        let apps = [
            RunningApp(bundleIdentifier: "com.apple.Safari", processIdentifier: 1001),
            RunningApp(bundleIdentifier: "com.google.Chrome", processIdentifier: 1002),
            RunningApp(bundleIdentifier: "com.tinyspeck.slackmacgap", processIdentifier: 1003),
        ]
        #expect(CallTargetDetector.target(from: apps) == nil)
    }

    @Test func findsZoomPID() {
        let apps = [
            RunningApp(bundleIdentifier: "com.apple.Safari", processIdentifier: 1001),
            RunningApp(bundleIdentifier: "us.zoom.xos", processIdentifier: 2002),
        ]
        #expect(CallTargetDetector.target(from: apps) == 2002)
    }

    @Test func findsTeamsPID() {
        let apps = [
            RunningApp(bundleIdentifier: "com.microsoft.teams2", processIdentifier: 3003)
        ]
        #expect(CallTargetDetector.target(from: apps) == 3003)
    }

    @Test func rejectsRetiredTeamsBundle() {
        // `com.microsoft.teams` is the retired Teams Classic bundle;
        // new Teams ships as `com.microsoft.teams2`. SPEC §2 locks
        // the native-Teams target to new Teams.
        let apps = [
            RunningApp(bundleIdentifier: "com.microsoft.teams", processIdentifier: 4004)
        ]
        #expect(CallTargetDetector.target(from: apps) == nil)
    }

    @Test func skipsAppsWithoutBundleIdentifier() {
        let apps = [
            RunningApp(bundleIdentifier: nil, processIdentifier: 5005),
            RunningApp(bundleIdentifier: "us.zoom.xos", processIdentifier: 5006),
        ]
        #expect(CallTargetDetector.target(from: apps) == 5006)
    }

    @Test func returnsFirstSupportedInOrder() {
        // `target(from:)` honors the caller's input order. The
        // production source is `NSWorkspace.runningApplications`,
        // whose order Apple does not specify — Phase 2a assumes at
        // most one supported client is running at once, so we never
        // rely on this tie behavior in production yet.
        let apps = [
            RunningApp(bundleIdentifier: "com.microsoft.teams2", processIdentifier: 6001),
            RunningApp(bundleIdentifier: "us.zoom.xos", processIdentifier: 6002),
        ]
        #expect(CallTargetDetector.target(from: apps) == 6001)
    }
}
