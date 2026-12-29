import Foundation
import JystCore
import Testing

@Suite("SpeakerLabeler")
struct SpeakerLabelerTests {
    // MARK: - Helpers

    private func word(_ text: String, _ start: Double, _ end: Double) -> WordTiming {
        WordTiming(text: text, startSeconds: start, endSeconds: end)
    }

    private func seg(_ start: Double, _ end: Double, raw: Int) -> DiarizationSegment {
        DiarizationSegment(startSeconds: start, endSeconds: end, rawSpeakerID: raw)
    }

    // MARK: - Empty inputs

    @Test("Empty words → empty output")
    func emptyWords() {
        let out = SpeakerLabeler.apply(
            words: [],
            diarization: [seg(0, 10, raw: 0)]
        )
        #expect(out.isEmpty)
    }

    @Test("Empty diarization → every word falls back to Speaker 1")
    func emptyDiarizationFallsBackToSpeaker1() {
        let out = SpeakerLabeler.apply(
            words: [word("hello", 0, 1), word("world", 1.1, 2)],
            diarization: []
        )
        #expect(out.count == 1)
        #expect(out[0].speaker == .speaker(1))
        #expect(out[0].text == "hello world")
    }

    @Test("Custom pauseThresholdSeconds propagates through the empty-diarization fallback")
    func emptyDiarizationHonorsCustomPauseThreshold() {
        // A 0.3 s gap would normally stay merged (default 1 s), but
        // with a 0.1 s threshold it splits. Guards against a future
        // divergence between SpeakerLabeler's and TranscriptGrouper's
        // threshold constants.
        let out = SpeakerLabeler.apply(
            words: [word("hello", 0, 0.5), word("world", 0.8, 1.2)],
            diarization: [],
            pauseThresholdSeconds: 0.1
        )
        #expect(out.count == 2)
        #expect(out[0].text == "hello")
        #expect(out[1].text == "world")
    }

    // MARK: - Single-speaker

    @Test("Single speaker, all words inside the segment → one Speaker 1 segment")
    func singleSpeaker() {
        let out = SpeakerLabeler.apply(
            words: [word("alpha", 0, 1), word("beta", 1.1, 2), word("gamma", 2.1, 3)],
            diarization: [seg(0, 5, raw: 7)]
        )
        #expect(out.count == 1)
        #expect(out[0].speaker == .speaker(1))
        #expect(out[0].text == "alpha beta gamma")
        #expect(out[0].startSeconds == 0)
        #expect(out[0].endSeconds == 3)
    }

    // MARK: - Multi-speaker

    @Test("Two speakers alternating → Speaker 1 / Speaker 2 in appearance order")
    func twoSpeakersAlternating() {
        let out = SpeakerLabeler.apply(
            words: [word("hi", 0, 1), word("hey", 2, 3), word("bye", 4, 5)],
            diarization: [
                seg(0, 1.5, raw: 0),
                seg(1.5, 3.5, raw: 1),
                seg(3.5, 5, raw: 0),
            ]
        )
        #expect(out.count == 3)
        #expect(out.map(\.speaker) == [.speaker(1), .speaker(2), .speaker(1)])
    }

    @Test("Out-of-order raw IDs remap to 1..N by first-appearance order")
    func outOfOrderRawIDsRemapped() {
        // Raw IDs in order of appearance: 5, 2, 5, 9 → canonical 1, 2, 1, 3.
        let out = SpeakerLabeler.apply(
            words: [
                word("one", 0, 0.5),
                word("two", 1, 1.5),
                word("three", 2, 2.5),
                word("four", 3, 3.5),
            ],
            diarization: [
                seg(0, 0.6, raw: 5),
                seg(0.9, 1.6, raw: 2),
                seg(1.9, 2.6, raw: 5),
                seg(2.9, 3.6, raw: 9),
            ]
        )
        #expect(
            out.map(\.speaker) == [
                .speaker(1), .speaker(2), .speaker(1), .speaker(3),
            ])
    }

    // MARK: - Overlap rule (Q2 → longer-overlap wins)

    @Test("Word in overlap region is attributed to the longer-overlapping speaker")
    func overlapLongerCoverageWins() {
        // Word spans 1.0 → 2.0. Segment A (raw 0) covers 0.0 → 1.3 (0.3 s overlap).
        // Segment B (raw 1) covers 1.4 → 3.0 (0.6 s overlap). B wins.
        let out = SpeakerLabeler.apply(
            words: [word("overlapping", 1.0, 2.0)],
            diarization: [seg(0, 1.3, raw: 0), seg(1.4, 3.0, raw: 1)]
        )
        #expect(out.count == 1)
        // Raw IDs 0 (never attributed to a word in isolation) and 1
        // (attributed to the only word) → canonical mapping assigns
        // 1 to raw ID 1 since it's the first (and only) appearance.
        #expect(out[0].speaker == .speaker(1))
    }

    @Test("Tied overlap resolves to the earlier segment in input order")
    func overlapTieResolvesStable() {
        // Both segments cover exactly the word's range → equal overlap.
        // Stable tiebreak keeps the first input segment (raw 7).
        let out = SpeakerLabeler.apply(
            words: [word("w", 1.0, 2.0)],
            diarization: [seg(1.0, 2.0, raw: 7), seg(1.0, 2.0, raw: 3)]
        )
        #expect(out.count == 1)
        #expect(out[0].speaker == .speaker(1))  // raw 7 → first canonical
    }

    // MARK: - Gap rule (Q1 → nearest-attach within 2 s, else drop)

    @Test("Word in a small gap attaches to the nearest segment within 2 s")
    func gapNearestAttachInsideThreshold() {
        // Segments at [0,1] and [3,4]; word at [1.8,2.1] is 0.8 s from
        // segment A's end and 0.9 s from segment B's start → A wins.
        let out = SpeakerLabeler.apply(
            words: [word("close", 1.8, 2.1)],
            diarization: [seg(0, 1, raw: 0), seg(3, 4, raw: 1)]
        )
        #expect(out.count == 1)
        #expect(out[0].speaker == .speaker(1))  // raw 0 is first-seen
    }

    @Test("Word beyond 2 s from any segment is dropped")
    func gapBeyondThresholdDropped() {
        // Segments at [0,1] and [10,11]; word at [5,5.2] is 4 s / 4.8 s
        // from either — beyond 2 s. Dropped.
        let out = SpeakerLabeler.apply(
            words: [
                word("inside", 0.1, 0.5),
                word("orphan", 5.0, 5.2),
                word("later", 10.2, 10.5),
            ],
            diarization: [seg(0, 1, raw: 0), seg(10, 11, raw: 1)]
        )
        #expect(out.count == 2)
        #expect(out[0].text == "inside")
        #expect(out[0].speaker == .speaker(1))
        #expect(out[1].text == "later")
        #expect(out[1].speaker == .speaker(2))
    }

    @Test("Attach threshold is configurable — 0.1 s is far too tight")
    func gapAttachThresholdConfigurable() {
        let out = SpeakerLabeler.apply(
            words: [word("close", 1.5, 1.6)],
            diarization: [seg(0, 1, raw: 0)],
            nearestAttachWithinSeconds: 0.1
        )
        #expect(out.isEmpty)
    }

    // MARK: - Grouping (pause + speaker change)

    @Test("Adjacent same-speaker words merge into one segment")
    func mergingAdjacentSameSpeaker() {
        let out = SpeakerLabeler.apply(
            words: [
                word("one", 0, 0.5),
                word("two", 0.6, 1.0),
                word("three", 1.1, 1.5),
            ],
            diarization: [seg(0, 2, raw: 0)]
        )
        #expect(out.count == 1)
        #expect(out[0].text == "one two three")
    }

    @Test("Long pause (> pauseThreshold) splits into separate segments even for the same speaker")
    func longPauseSplits() {
        let out = SpeakerLabeler.apply(
            words: [
                word("hello", 0, 0.5),
                word("later", 5.0, 5.5),  // 4.5 s pause > 1 s threshold
            ],
            diarization: [seg(0, 10, raw: 0)]
        )
        #expect(out.count == 2)
        #expect(out[0].text == "hello")
        #expect(out[1].text == "later")
        #expect(out[0].speaker == out[1].speaker)
    }

    @Test("Speaker change splits even without a pause")
    func speakerChangeSplits() {
        let out = SpeakerLabeler.apply(
            words: [
                word("a", 0, 0.5),
                word("b", 0.6, 1.0),  // no pause, different speaker
            ],
            diarization: [seg(0, 0.55, raw: 0), seg(0.55, 1.1, raw: 1)]
        )
        #expect(out.count == 2)
        #expect(out[0].speaker == .speaker(1))
        #expect(out[1].speaker == .speaker(2))
    }

    // MARK: - Dropped-word edge cases

    @Test("A dropped word between two same-speaker runs still splits the run (no bridging)")
    func droppedWordSplitsRun() {
        // Words at [0], [5 — orphan, dropped], [10] with the only
        // segments at [0,1] and [9.5,10.5]. Even though both kept
        // words map to Speaker 1 (raw 0), the dropped orphan in the
        // middle ends the first run.
        let out = SpeakerLabeler.apply(
            words: [
                word("start", 0.1, 0.5),
                word("gone", 5.0, 5.2),
                word("end", 10.0, 10.4),
            ],
            diarization: [seg(0, 1, raw: 0), seg(9.5, 10.5, raw: 0)]
        )
        #expect(out.count == 2)
        #expect(out[0].text == "start")
        #expect(out[1].text == "end")
        #expect(out[0].speaker == .speaker(1))
        #expect(out[1].speaker == .speaker(1))
    }

    @Test("All words dropped → empty output, no crash")
    func allDroppedEmpty() {
        let out = SpeakerLabeler.apply(
            words: [word("orphan", 100, 100.5)],
            diarization: [seg(0, 1, raw: 0)]
        )
        #expect(out.isEmpty)
    }

    // MARK: - Transcript ordering invariants

    @Test("Output segments are in chronological order")
    func outputIsChronological() {
        let out = SpeakerLabeler.apply(
            words: [
                word("a", 0, 0.5),
                word("b", 2, 2.5),
                word("c", 4, 4.5),
                word("d", 6, 6.5),
            ],
            diarization: [
                seg(0, 1, raw: 0),
                seg(1.5, 3, raw: 1),
                seg(3.5, 5, raw: 0),
                seg(5.5, 7, raw: 1),
            ]
        )
        let starts = out.map(\.startSeconds)
        #expect(starts == starts.sorted())
    }
}
