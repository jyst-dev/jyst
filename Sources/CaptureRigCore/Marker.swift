import Foundation

/// A short frequency sweep that identifies one event in a recording.
///
/// Every event in a scenario uses its own sweep, so finding a sweep in a
/// lane says who was recorded and exactly when, without speech recognition.
/// Sweeps stay under 6.5 kHz because the lanes are 16 kHz.
public struct Marker: Sendable, Hashable {
    public static let durationSeconds = 0.5
    public static let count = sweeps.count

    private static let sweeps: [(from: Double, to: Double)] = [
        (800, 2_400), (2_400, 800),
        (1_600, 4_800), (4_800, 1_600),
        (3_000, 6_500), (6_500, 3_000),
        (800, 6_500), (6_500, 800),
    ]

    public let id: Int

    public init(id: Int) {
        precondition(Self.sweeps.indices.contains(id), "no marker \(id)")
        self.id = id
    }

    public func samples(sampleRate: Double) -> [Float] {
        let (from, to) = Self.sweeps[id]
        let count = Int(Self.durationSeconds * sampleRate)
        let slope = (to - from) / Self.durationSeconds
        let fadeSeconds = 0.02
        return (0..<count).map { index in
            let t = Double(index) / sampleRate
            let phase = 2 * Double.pi * (from * t + slope * t * t / 2)
            let edge = min(t, Self.durationSeconds - t) / fadeSeconds
            return Float(sin(phase) * min(1, max(0, edge)))
        }
    }
}
