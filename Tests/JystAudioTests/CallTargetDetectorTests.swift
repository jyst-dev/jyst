import Foundation
import Testing

@testable import JystAudio

@Suite("CallTargetDetector")
struct CallTargetDetectorTests {
    typealias RunningApp = CallTargetDetector.RunningApp
    typealias Target = CallTargetDetector.Target

    // Stable test URLs. These do not need to exist on disk — the
    // detector only threads them through to the returned `Target`
    // for the recorder to enumerate at start time.
    private static let zoomURL = URL(fileURLWithPath: "/Applications/zoom.us.app")
    private static let teamsURL = URL(
        fileURLWithPath: "/Applications/Microsoft Teams.app"
    )
    private static let safariURL = URL(fileURLWithPath: "/Applications/Safari.app")
    private static let chromeURL = URL(
        fileURLWithPath: "/Applications/Google Chrome.app"
    )
    private static let slackURL = URL(fileURLWithPath: "/Applications/Slack.app")

    @Test func returnsNilWhenNoAppsRunning() {
        #expect(CallTargetDetector.target(from: []) == nil)
    }

    @Test func returnsNilForUnsupportedBundles() {
        let apps = [
            RunningApp(
                bundleIdentifier: "com.apple.Safari",
                bundleURL: Self.safariURL,
                processIdentifier: 1001),
            RunningApp(
                bundleIdentifier: "com.google.Chrome",
                bundleURL: Self.chromeURL,
                processIdentifier: 1002),
            RunningApp(
                bundleIdentifier: "com.tinyspeck.slackmacgap",
                bundleURL: Self.slackURL,
                processIdentifier: 1003),
        ]
        #expect(CallTargetDetector.target(from: apps) == nil)
    }

    @Test func findsZoomTarget() {
        let apps = [
            RunningApp(
                bundleIdentifier: "com.apple.Safari",
                bundleURL: Self.safariURL,
                processIdentifier: 1001),
            RunningApp(
                bundleIdentifier: "us.zoom.xos",
                bundleURL: Self.zoomURL,
                processIdentifier: 2002),
        ]
        let expected = Target(
            processIdentifier: 2002,
            bundleIdentifier: "us.zoom.xos",
            bundleURL: Self.zoomURL
        )
        #expect(CallTargetDetector.target(from: apps) == expected)
    }

    @Test func findsTeamsTarget() {
        let apps = [
            RunningApp(
                bundleIdentifier: "com.microsoft.teams2",
                bundleURL: Self.teamsURL,
                processIdentifier: 3003)
        ]
        let expected = Target(
            processIdentifier: 3003,
            bundleIdentifier: "com.microsoft.teams2",
            bundleURL: Self.teamsURL
        )
        #expect(CallTargetDetector.target(from: apps) == expected)
    }

    @Test func rejectsRetiredTeamsBundle() {
        // `com.microsoft.teams` is the retired Teams Classic bundle;
        // new Teams ships as `com.microsoft.teams2`. SPEC §2 locks
        // the native-Teams target to new Teams.
        let apps = [
            RunningApp(
                bundleIdentifier: "com.microsoft.teams",
                bundleURL: Self.teamsURL,
                processIdentifier: 4004)
        ]
        #expect(CallTargetDetector.target(from: apps) == nil)
    }

    @Test func skipsAppsWithoutBundleIdentifier() {
        let apps = [
            RunningApp(
                bundleIdentifier: nil,
                bundleURL: Self.zoomURL,
                processIdentifier: 5005),
            RunningApp(
                bundleIdentifier: "us.zoom.xos",
                bundleURL: Self.zoomURL,
                processIdentifier: 5006),
        ]
        #expect(CallTargetDetector.target(from: apps)?.processIdentifier == 5006)
    }

    @Test func skipsAppsWithoutBundleURL() {
        // The recorder needs the bundle root to enumerate the
        // process tree. A supported bundle id without a URL (rare —
        // sandboxed system service, LaunchServices quirk) is not
        // usable; fall through to the next candidate.
        let apps = [
            RunningApp(
                bundleIdentifier: "us.zoom.xos",
                bundleURL: nil,
                processIdentifier: 7001),
            RunningApp(
                bundleIdentifier: "com.microsoft.teams2",
                bundleURL: Self.teamsURL,
                processIdentifier: 7002),
        ]
        #expect(CallTargetDetector.target(from: apps)?.processIdentifier == 7002)
    }

    @Test func returnsFirstSupportedInOrder() {
        // `target(from:)` honors the caller's input order. The
        // production source is `NSWorkspace.runningApplications`,
        // whose order Apple does not specify — Phase 2a assumes at
        // most one supported client is running at once, so we never
        // rely on this tie behavior in production yet.
        let apps = [
            RunningApp(
                bundleIdentifier: "com.microsoft.teams2",
                bundleURL: Self.teamsURL,
                processIdentifier: 6001),
            RunningApp(
                bundleIdentifier: "us.zoom.xos",
                bundleURL: Self.zoomURL,
                processIdentifier: 6002),
        ]
        #expect(CallTargetDetector.target(from: apps)?.processIdentifier == 6001)
    }
}
