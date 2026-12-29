import Foundation

/// Attributes each ASR word to a speaker from a diarization timeline
/// and groups adjacent same-speaker words into `TranscriptSegment`s.
///
/// Pure value-type reducer: takes word timings + raw diarization
/// segments and returns labeled segments. Lives in `JystCore` with no
/// FluidAudio dependency so every rule below is unit-testable without
/// a model in the loop.
///
/// ## Rules (Issue #42)
///
/// - **Rename.** Diarization models return arbitrary raw speaker IDs
///   (possibly 0-based, non-contiguous, unordered). We remap them to
///   `Speaker 1..N` by first-appearance order over the words, so the
///   first voice the user hears is always `Speaker 1`.
///
/// - **Overlap (Q2 in #42 → option A).** When a word's time range
///   falls inside more than one diarization segment, pick the segment
///   with the greatest overlap-coverage of that word's duration. Keeps
///   the Markdown single-speaker-per-line and makes a reasonable call
///   most of the time; fringe overlaps become small mis-attributions,
///   not visible `Speaker 1 + Speaker 2` noise.
///
/// - **Gap (Q1 in #42 → option A, 2 s).** When a word's time range
///   does not intersect any diarization segment, attach it to the
///   nearest segment within `nearestAttachWithinSeconds` (default
///   2 s). Beyond the threshold, the word is dropped — losing a
///   handful of fringe words is better than mis-attributing a whole
///   sentence from an untracked speaker.
///
/// - **Empty diarization.** If the diarization input has no segments
///   (model crashed, empty audio, misconfigured call site), every
///   word falls back to `.speaker(1)`. The user still gets their
///   transcript; it just looks single-speaker.
///
/// - **Grouping.** Adjacent words attributed to the same speaker are
///   merged into one `TranscriptSegment`, unless the gap between them
///   exceeds `pauseThresholdSeconds` (same heuristic as
///   `TranscriptGrouper` for Lane A — SPEC §9.3 "one line per
///   utterance").
public enum SpeakerLabeler {
    public static let defaultNearestAttachWithinSeconds: TimeInterval = 2.0
    public static let defaultPauseThresholdSeconds: TimeInterval =
        TranscriptGrouper.defaultPauseThresholdSeconds

    public static func apply(
        words: [WordTiming],
        diarization: [DiarizationSegment],
        nearestAttachWithinSeconds: TimeInterval = defaultNearestAttachWithinSeconds,
        pauseThresholdSeconds: TimeInterval = defaultPauseThresholdSeconds
    ) -> [TranscriptSegment] {
        guard !words.isEmpty else { return [] }

        // Fallback: no diarization info at all → single-speaker
        // transcript so we never lose words to a model mishap.
        guard !diarization.isEmpty else {
            return TranscriptGrouper.group(
                words: words,
                speaker: .speaker(1),
                pauseThresholdSeconds: pauseThresholdSeconds
            )
        }

        // Step 1: attribute each word to a raw speaker ID (or `nil` if
        // it falls in a gap beyond the attach threshold).
        let attributed: [(word: WordTiming, rawID: Int?)] = words.map { word in
            let rawID = pickSpeaker(
                for: word,
                in: diarization,
                nearestAttachWithinSeconds: nearestAttachWithinSeconds
            )
            return (word, rawID)
        }

        // Step 2: remap raw IDs to canonical 1..N by first appearance.
        var rawToCanonical: [Int: Int] = [:]
        var nextCanonical = 1
        for (_, rawID) in attributed {
            guard let rawID else { continue }
            if rawToCanonical[rawID] == nil {
                rawToCanonical[rawID] = nextCanonical
                nextCanonical += 1
            }
        }

        // Step 3: walk the attributed words, split on speaker change
        // OR on a pause longer than `pauseThresholdSeconds`. Dropped
        // words (rawID nil) end the current run without contributing
        // to it, matching the "drop beyond 2 s" rule.
        var segments: [TranscriptSegment] = []
        var currentRun: [WordTiming] = []
        var currentSpeaker: TranscriptSegment.Speaker?

        for (word, rawID) in attributed {
            guard let rawID, let canonical = rawToCanonical[rawID] else {
                // Dropped word — flush current run and skip.
                flush(&currentRun, speaker: currentSpeaker, into: &segments)
                currentSpeaker = nil
                continue
            }
            let speaker: TranscriptSegment.Speaker = .speaker(canonical)

            let speakerChanged = currentSpeaker != nil && currentSpeaker != speaker
            // Only check pause when the speaker hasn't changed —
            // across a speaker change, "time since the previous
            // speaker's last word" is a semantically meaningless
            // quantity and we're flushing anyway.
            let shouldFlush: Bool
            if speakerChanged {
                shouldFlush = true
            } else if let last = currentRun.last,
                word.startSeconds - last.endSeconds > pauseThresholdSeconds
            {
                shouldFlush = true
            } else {
                shouldFlush = false
            }

            if shouldFlush {
                flush(&currentRun, speaker: currentSpeaker, into: &segments)
            }
            currentRun.append(word)
            currentSpeaker = speaker
        }
        flush(&currentRun, speaker: currentSpeaker, into: &segments)

        return segments
    }

    // MARK: - Private

    /// Returns the raw diarization speaker ID that best matches the
    /// word, or `nil` when the word is beyond the attach threshold of
    /// every segment.
    ///
    /// Floating-point note: comparisons use the configured threshold
    /// directly. Timings from FluidAudio come from accumulated frame
    /// counts, so differences at the exact threshold boundary can
    /// round either way. For borderline cases this is a soft rather
    /// than a hard decision — consistent, but not bit-stable across
    /// different timing paths that compute the same nominal value.
    private static func pickSpeaker(
        for word: WordTiming,
        in diarization: [DiarizationSegment],
        nearestAttachWithinSeconds: TimeInterval
    ) -> Int? {
        // Zero-duration words (e.g. Parakeet TDT punctuation tokens
        // where `start == end`) can't be picked by overlap-length,
        // so handle them up-front: the first containing segment wins.
        // This keeps the "no overlap → gap step" branch below truly
        // unreachable for zero-duration words that happen to land
        // inside a segment, and keeps the ordering intuitive
        // (containing segment > any nearby segment).
        if word.startSeconds == word.endSeconds {
            for segment in diarization
            where segment.startSeconds <= word.startSeconds
                && word.startSeconds <= segment.endSeconds
            {
                return segment.rawSpeakerID
            }
        }

        // Overlap-coverage: pick the segment that overlaps the word's
        // [start, end] range the most. Ties resolve to the earlier
        // segment in input order (stable).
        var bestOverlap: TimeInterval = 0
        var bestID: Int?
        for segment in diarization {
            let overlapStart = max(word.startSeconds, segment.startSeconds)
            let overlapEnd = min(word.endSeconds, segment.endSeconds)
            let overlap = overlapEnd - overlapStart
            if overlap > bestOverlap {
                bestOverlap = overlap
                bestID = segment.rawSpeakerID
            }
        }
        if let bestID {
            return bestID
        }

        // Gap: no segment overlaps the word (and the word has a real
        // duration — zero-duration containment was handled above).
        // Fall back to the nearest segment within the attach
        // threshold. Distance is measured from the word's time range
        // to the segment's time range — if the word ends before the
        // segment starts the distance is `segment.start - word.end`;
        // if the word starts after the segment ends, it's
        // `word.start - segment.end`.
        var nearestDistance: TimeInterval = .infinity
        var nearestID: Int?
        for segment in diarization {
            let distance: TimeInterval =
                word.endSeconds < segment.startSeconds
                ? segment.startSeconds - word.endSeconds
                : word.startSeconds - segment.endSeconds
            if distance < nearestDistance {
                nearestDistance = distance
                nearestID = segment.rawSpeakerID
            }
        }
        if nearestDistance <= nearestAttachWithinSeconds {
            return nearestID
        }
        return nil
    }

    private static func flush(
        _ words: inout [WordTiming],
        speaker: TranscriptSegment.Speaker?,
        into segments: inout [TranscriptSegment]
    ) {
        if words.isEmpty { return }
        // `currentSpeaker` is always set in step with `currentRun` in
        // the caller, so a non-empty run always has a speaker. If a
        // future refactor breaks that invariant we want to fail loud
        // in Debug, not silently lose a run of words.
        guard let speaker else {
            assertionFailure("flush: non-empty run of \(words.count) words with no speaker")
            words.removeAll()
            return
        }
        let text = words.map(\.text).joined(separator: " ")
        segments.append(
            TranscriptSegment(
                startSeconds: words.first?.startSeconds ?? 0,
                endSeconds: words.last?.endSeconds ?? 0,
                text: text,
                speaker: speaker
            )
        )
        words.removeAll()
    }
}
