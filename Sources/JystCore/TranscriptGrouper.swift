import Foundation

/// Groups a word timeline into utterance-level `TranscriptSegment`s.
///
/// FluidAudio's ASR returns per-token / per-word timings, not
/// per-utterance segments. SPEC §9.3 renders one line per utterance,
/// so we need to decide where to split. v0.1.0 uses a simple
/// pause-length heuristic: a gap larger than `pauseThresholdSeconds`
/// between the previous word's end and the next word's start opens a
/// new segment. That matches how English speakers naturally pause
/// between sentences and keeps the algorithm testable without ASR.
///
/// This is intentionally not punctuation-aware. Parakeet TDT does
/// emit punctuation in some vocabulary configurations, but relying
/// on it in v0.1.0 would couple us to the current model's behavior.
public enum TranscriptGrouper {
    public static let defaultPauseThresholdSeconds: TimeInterval = 1.0

    /// Groups `words` into segments. `speaker` labels every produced
    /// segment — Lane A always carries `.you` (SPEC §7).
    public static func group(
        words: [WordTiming],
        speaker: TranscriptSegment.Speaker,
        pauseThresholdSeconds: TimeInterval = defaultPauseThresholdSeconds
    ) -> [TranscriptSegment] {
        guard !words.isEmpty else { return [] }

        var segments: [TranscriptSegment] = []
        var current: [WordTiming] = [words[0]]

        for word in words.dropFirst() {
            let gap = word.startSeconds - (current.last?.endSeconds ?? word.startSeconds)
            if gap > pauseThresholdSeconds {
                segments.append(Self.segment(from: current, speaker: speaker))
                current = [word]
            } else {
                current.append(word)
            }
        }
        segments.append(Self.segment(from: current, speaker: speaker))
        return segments
    }

    private static func segment(
        from words: [WordTiming],
        speaker: TranscriptSegment.Speaker
    ) -> TranscriptSegment {
        let text = words.map(\.text).joined(separator: " ")
        return TranscriptSegment(
            startSeconds: words.first?.startSeconds ?? 0,
            endSeconds: words.last?.endSeconds ?? 0,
            text: text,
            speaker: speaker
        )
    }
}
