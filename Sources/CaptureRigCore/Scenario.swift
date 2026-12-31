import Foundation

/// What plays, and what changes, during one recording. Times are seconds
/// after both recorders have started.
public struct Scenario: Sendable {
    public struct Event: Sendable {
        public let marker: Marker
        public let at: Double
    }

    /// One audio process inside the fake call app.
    public struct Participant: Sendable {
        public let events: [Event]
        /// Nil: running before the recording starts. Otherwise when it launches.
        public let launchesAt: Double?
        /// Nil: its audio output is open as soon as it runs, as in a call that
        /// is under way. Otherwise when it opens; until then the call app
        /// plays nothing at all, not even silence.
        public let opensOutputAt: Double?
    }

    public enum Change: String, Sendable {
        case microphone
        case output
    }

    public let name: String
    public let summary: String
    public let participants: [Participant]
    /// Played into the room, for the microphone to pick up.
    public let localEvents: [Event]
    public let change: (kind: Change, at: Double)?
    public let duration: Double

    public var callEvents: [Event] { participants.flatMap(\.events) }

    public static let all: [Scenario] = [
        Scenario(
            name: "participants",
            summary: "Three participants, two of them talking at once",
            participants: [
                participant([(1, 1.0)]),
                participant([(3, 3.0), (5, 7.0)]),
                participant([(4, 3.2)]),
            ],
            localEvents: events([(0, 2.0), (2, 5.0), (6, 8.5)]),
            change: nil,
            duration: 9.5),
        Scenario(
            name: "late-process",
            summary: "The call app starts a new audio process mid-recording",
            participants: [
                participant([(1, 1.0), (3, 8.0)]),
                participant([(5, 6.5)], launchesAt: 3.0),
            ],
            localEvents: events([(0, 2.0), (2, 9.0)]),
            change: nil,
            duration: 10),
        Scenario(
            name: "silent-start",
            summary: "The call app plays nothing for the first seconds",
            participants: [participant([(1, 5.0), (3, 8.0)], opensOutputAt: 4.0)],
            localEvents: events([(0, 1.5), (2, 6.5)]),
            change: nil,
            duration: 9.5),
        Scenario(
            name: "microphone-change",
            summary: "The default microphone changes mid-recording",
            participants: [participant([(1, 1.0), (3, 8.0), (5, 10.0)])],
            localEvents: events([(0, 2.0), (2, 9.0), (6, 11.0)]),
            change: (.microphone, 3.5),
            duration: 12),
        Scenario(
            name: "output-change",
            summary: "The default output changes mid-recording",
            participants: [participant([(1, 1.0), (3, 8.0), (5, 10.0)])],
            localEvents: events([(0, 2.0), (2, 9.0), (6, 11.0)]),
            change: (.output, 3.5),
            duration: 12),
    ]

    private static func events(_ pairs: [(Int, Double)]) -> [Event] {
        pairs.map { Event(marker: Marker(id: $0.0), at: $0.1) }
    }

    private static func participant(
        _ pairs: [(Int, Double)], launchesAt: Double? = nil, opensOutputAt: Double? = nil
    ) -> Participant {
        Participant(
            events: events(pairs), launchesAt: launchesAt, opensOutputAt: opensOutputAt)
    }
}
