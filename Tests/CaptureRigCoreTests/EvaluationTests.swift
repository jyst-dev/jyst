import Foundation
import Testing

@testable import CaptureRigCore

/// The rig is only useful if it fails when capture breaks, so each test here
/// damages a good recording in one way and expects the matching check to fail.
@Suite("Capture rig evaluation")
struct EvaluationTests {
    private static let rate = MarkerDetector.sampleRate
    private static let eventsStart = 0.5
    private static let scenario = Scenario.all[0]
    private static let stop = eventsStart + scenario.duration

    private static func lane(_ events: [Scenario.Event], gain: Float, noise: Float) -> [Float] {
        var generator = SystemRandomNumberGenerator()
        var lane = (0..<Int(stop * rate)).map { _ in
            noise == 0 ? 0 : Float.random(in: -noise...noise, using: &generator)
        }
        for event in events {
            let start = Int((eventsStart + event.at) * rate)
            for (index, sample) in event.marker.samples(sampleRate: rate).enumerated() {
                lane[start + index] += sample * gain
            }
        }
        return lane
    }

    private static let goodA = lane(scenario.localEvents, gain: 0.05, noise: 0.01)
    private static let goodB = lane(scenario.callEvents, gain: 0.3, noise: 0)

    private func failures(laneA: [Float] = goodA, laneB: [Float] = goodB) -> Set<String> {
        let evaluation = Evaluation(
            scenario: Self.scenario, laneA: laneA, laneB: laneB,
            eventsStart: Self.eventsStart, stop: Self.stop)
        return Set(evaluation.checks.filter { !$0.passed }.map(\.name))
    }

    @Test func goodRecordingPasses() {
        #expect(failures().isEmpty)
    }

    @Test func silentLaneFails() {
        let silent = [Float](repeating: 0, count: Self.goodB.count)
        #expect(failures(laneB: silent).contains("Every participant is in Lane B"))
        #expect(failures(laneA: silent).contains("You is in Lane A"))
    }

    @Test func missingParticipantFails() {
        let events = Self.scenario.participants.dropLast().flatMap(\.events)
        let laneB = Self.lane(events, gain: 0.3, noise: 0)
        #expect(failures(laneB: laneB) == ["Every participant is in Lane B"])
    }

    @Test func localAudioInLaneBFails() {
        let laneB = zip(Self.goodB, Self.goodA).map { $0 + $1 }
        #expect(failures(laneB: laneB).contains("You is not in Lane B"))
    }

    @Test func unfilledGapFails() {
        // Half a second lost between the first and second local markers.
        var laneA = Self.goodA
        let cut = Int((Self.eventsStart + 3.5) * Self.rate)
        laneA.removeSubrange(cut..<(cut + Int(0.5 * Self.rate)))
        #expect(
            failures(laneA: laneA) == ["Lane A keeps time", "Lanes line up at the end"])
    }

    @Test func lateGapInLaneBFails() {
        // Before the last call marker in time, which is not the last one in
        // the scenario's participant order.
        var laneB = Self.goodB
        let cut = Int((Self.eventsStart + 5) * Self.rate)
        laneB.removeSubrange(cut..<(cut + Int(0.6 * Self.rate)))
        #expect(
            failures(laneB: laneB) == ["Lane B keeps time", "Lanes line up at the end"])
    }

    @Test func lateLaneFails() {
        let laneB = Array(Self.goodB.dropFirst(Int(0.4 * Self.rate)))
        #expect(
            failures(laneB: laneB)
                == ["Lanes line up at the start", "Lanes line up at the end"])
    }

    @Test func recordingThatStopsEarlyFails() {
        let laneB = Array(Self.goodB.dropLast(Int(0.8 * Self.rate)))
        #expect(failures(laneB: laneB) == ["Lane B runs to the end"])
    }

    @Test func markersAreDistinct() {
        let detector = MarkerDetector()
        let padding = [Float](repeating: 0, count: Int(Self.rate))
        for played in 0..<Marker.count {
            let lane = padding + Marker(id: played).samples(sampleRate: Self.rate) + padding
            for searched in 0..<Marker.count where searched != played {
                let match = detector.find(
                    Marker(id: searched), in: lane, minimumCorrelation: Evaluation.callCorrelation)
                #expect(match == nil, "marker \(searched) matched marker \(played)")
            }
        }
    }

    @Test func scenariosNeverReuseAMarker() {
        for scenario in Scenario.all {
            let ids = (scenario.callEvents + scenario.localEvents).map(\.marker.id)
            #expect(Set(ids).count == ids.count, "\(scenario.name)")
        }
    }
}
