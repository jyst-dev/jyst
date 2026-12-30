import Foundation

/// Checks two recorded lanes against what the scenario played.
public struct Evaluation: Sendable {
    public struct Check: Sendable, Codable, Equatable {
        public let name: String
        public let passed: Bool
        public let detail: String
    }

    /// Two people usually leave about 0.2 s between turns, so a larger error
    /// can put the lines of a note in the wrong order.
    public static let toleranceSeconds = 0.2
    /// Looser, because sound still on its way from the speaker to the
    /// microphone when recording stops is not lost audio. This only has to
    /// catch a lane that stopped before the other.
    static let endToleranceSeconds = 0.5
    /// The tap is a direct copy, so a real capture matches closely.
    static let callCorrelation = 0.5
    /// The microphone hears the marker through the room.
    static let roomCorrelation = 0.12

    public let checks: [Check]
    public var passed: Bool { checks.allSatisfy(\.passed) }

    private struct Located {
        let marker: Marker
        /// Lane position minus the time the marker played. Constant while a
        /// lane keeps time, and equal in both lanes when they are aligned.
        let shift: Double
    }

    /// `eventsStart` and `stop` are seconds after the first recorder was asked
    /// to start; scenario times count from `eventsStart`.
    public init(
        scenario: Scenario, laneA: [Float], laneB: [Float], eventsStart: Double, stop: Double
    ) {
        let detector = MarkerDetector()
        var checks: [Check] = []

        func locate(
            _ events: [Scenario.Event], in lane: [Float], minimum: Double, name: String
        ) -> [Located] {
            guard lane.contains(where: { $0 != 0 }) else {
                checks.append(
                    Check(
                        name: name, passed: false,
                        detail: lane.isEmpty ? "the lane is empty" : "the lane is pure silence"))
                return []
            }
            var found: [Located] = []
            var missing: [String] = []
            var weakest = 1.0
            for event in events {
                guard
                    let match = detector.find(event.marker, in: lane, minimumCorrelation: minimum)
                else {
                    missing.append("marker \(event.marker.id) at \(event.at) s")
                    continue
                }
                weakest = min(weakest, match.correlation)
                found.append(
                    Located(
                        marker: event.marker, shift: match.position - (eventsStart + event.at)))
            }
            let detail =
                missing.isEmpty
                ? String(format: "all %d found, weakest match %.2f", events.count, weakest)
                : "missing " + missing.joined(separator: ", ")
            checks.append(Check(name: name, passed: missing.isEmpty, detail: detail))
            return found
        }

        let local = locate(
            scenario.localEvents, in: laneA, minimum: Self.roomCorrelation,
            name: "You is in Lane A")
        let call = locate(
            scenario.callEvents, in: laneB, minimum: Self.callCorrelation,
            name: "Every participant is in Lane B")

        let leaked = scenario.localEvents.filter {
            detector.find($0.marker, in: laneB, minimumCorrelation: Self.roomCorrelation) != nil
        }
        checks.append(
            Check(
                name: "You is not in Lane B", passed: leaked.isEmpty,
                detail: leaked.isEmpty
                    ? "no local marker found"
                    : "found marker " + leaked.map { "\($0.marker.id)" }.joined(separator: ", ")))

        for (lane, samples, located) in [("Lane A", laneA, local), ("Lane B", laneB, call)] {
            checks.append(Self.steadyCheck(lane: lane, located: located))
            checks.append(
                Self.lengthCheck(lane: lane, samples: samples, located: located, stop: stop))
        }
        checks.append(Self.alignmentCheck(local: local, call: call, atEnd: false))
        checks.append(Self.alignmentCheck(local: local, call: call, atEnd: true))
        self.checks = checks
    }

    private static func steadyCheck(lane: String, located: [Located]) -> Check {
        let name = "\(lane) keeps time"
        guard located.count >= 2, let first = located.first else {
            return Check(name: name, passed: false, detail: "too few markers to measure")
        }
        let worst = located.map { $0.shift - first.shift }.max { abs($0) < abs($1) } ?? 0
        return Check(
            name: name, passed: abs(worst) <= toleranceSeconds,
            detail: String(format: "moves by up to %+.3f s", worst))
    }

    private static func lengthCheck(
        lane: String, samples: [Float], located: [Located], stop: Double
    ) -> Check {
        let name = "\(lane) runs to the end"
        guard let last = located.last else {
            return Check(name: name, passed: false, detail: "no marker to measure from")
        }
        // A lane that starts late is short at the front; that is the
        // alignment check's finding, so only the end is judged here.
        let length = Double(samples.count) / MarkerDetector.sampleRate
        let missing = stop + last.shift - length
        return Check(
            name: name, passed: abs(missing) <= endToleranceSeconds,
            detail: String(format: "%.2f s recorded, %+.3f s missing at the end", length, missing))
    }

    private static func alignmentCheck(local: [Located], call: [Located], atEnd: Bool) -> Check {
        let name = "Lanes line up at the \(atEnd ? "end" : "start")"
        guard let a = atEnd ? local.last : local.first, let b = atEnd ? call.last : call.first
        else {
            return Check(name: name, passed: false, detail: "a lane has no markers")
        }
        let offset = a.shift - b.shift
        return Check(
            name: name, passed: abs(offset) <= toleranceSeconds,
            detail: String(
                format: "Lane A is %.3f s %@ than Lane B", abs(offset),
                offset < 0 ? "earlier" : "later"))
    }
}
