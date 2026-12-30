import Accelerate
import Foundation

/// Finds markers in a recorded lane by normalized cross-correlation.
public struct MarkerDetector: Sendable {
    public struct Match: Sendable, Equatable {
        /// Where the marker starts, in seconds from the start of the lane.
        public let position: Double
        /// 0...1, how closely the lane matches the marker there.
        public let correlation: Double
        /// How far the match stands out from the rest of the lane.
        public let prominence: Double
    }

    public static let sampleRate = 16_000.0
    static let minimumProminence = 1.5

    public init() {}

    /// The best match for `marker`, or nil when nothing in the lane reaches
    /// `minimumCorrelation` and stands out from the rest of the lane.
    public func find(_ marker: Marker, in lane: [Float], minimumCorrelation: Double) -> Match? {
        guard let match = best(marker, in: lane),
            match.correlation >= minimumCorrelation,
            match.prominence >= Self.minimumProminence
        else { return nil }
        return match
    }

    func best(_ marker: Marker, in lane: [Float]) -> Match? {
        let template = marker.samples(sampleRate: Self.sampleRate)
        guard lane.count > template.count else { return nil }
        let positions = lane.count - template.count + 1

        var products = [Float](repeating: 0, count: positions)
        vDSP_conv(
            lane, 1, template, 1, &products, 1,
            vDSP_Length(positions), vDSP_Length(template.count))

        let templateEnergy = template.reduce(0.0) { $0 + Double($1) * Double($1) }
        // Below about -80 dBFS a window is treated as silence, so rounding
        // noise in a digitally silent lane cannot look like a match.
        let silence = 1e-8 * Double(template.count)
        var windowEnergy = lane.prefix(template.count).reduce(0.0) {
            $0 + Double($1) * Double($1)
        }
        var scores = [Double](repeating: 0, count: positions)
        for index in 0..<positions {
            if index > 0 {
                let leaving = Double(lane[index - 1])
                let entering = Double(lane[index + template.count - 1])
                windowEnergy += entering * entering - leaving * leaving
            }
            guard windowEnergy > silence else { continue }
            scores[index] =
                abs(Double(products[index])) / (templateEnergy * windowEnergy).squareRoot()
        }

        guard let peak = scores.indices.max(by: { scores[$0] < scores[$1] }), scores[peak] > 0
        else { return nil }
        let guardSamples = Int(Marker.durationSeconds * Self.sampleRate)
        var background = 0.0
        for index in scores.indices where abs(index - peak) > guardSamples {
            background = max(background, scores[index])
        }
        return Match(
            position: Double(peak) / Self.sampleRate,
            correlation: scores[peak],
            prominence: scores[peak] / max(background, 0.001))
    }
}
