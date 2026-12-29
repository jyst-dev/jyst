import Testing

@testable import JystCore

@Test func emptyWordListProducesNoSegments() {
    let segments = TranscriptGrouper.group(words: [], speaker: .you)
    #expect(segments.isEmpty)
}

@Test func singleWordProducesOneSegment() {
    let segments = TranscriptGrouper.group(
        words: [WordTiming(text: "hello", startSeconds: 0, endSeconds: 0.5)],
        speaker: .you
    )
    #expect(segments.count == 1)
    #expect(segments[0].text == "hello")
    #expect(segments[0].speaker == .you)
    #expect(segments[0].startSeconds == 0)
    #expect(segments[0].endSeconds == 0.5)
}

@Test func contiguousWordsStayInOneSegment() {
    let words = [
        WordTiming(text: "the", startSeconds: 0.0, endSeconds: 0.3),
        WordTiming(text: "quick", startSeconds: 0.35, endSeconds: 0.7),
        WordTiming(text: "brown", startSeconds: 0.75, endSeconds: 1.1),
        WordTiming(text: "fox", startSeconds: 1.15, endSeconds: 1.5),
    ]
    let segments = TranscriptGrouper.group(
        words: words, speaker: .you, pauseThresholdSeconds: 1.0
    )
    #expect(segments.count == 1)
    #expect(segments[0].text == "the quick brown fox")
    #expect(segments[0].startSeconds == 0.0)
    #expect(segments[0].endSeconds == 1.5)
}

@Test func pauseLongerThanThresholdSplitsSegment() {
    let words = [
        WordTiming(text: "hello", startSeconds: 0.0, endSeconds: 0.5),
        WordTiming(text: "world", startSeconds: 2.0, endSeconds: 2.5),
    ]
    let segments = TranscriptGrouper.group(
        words: words, speaker: .you, pauseThresholdSeconds: 1.0
    )
    #expect(segments.count == 2)
    #expect(segments[0].text == "hello")
    #expect(segments[1].text == "world")
    #expect(segments[0].endSeconds == 0.5)
    #expect(segments[1].startSeconds == 2.0)
}

@Test func pauseAtThresholdBoundaryStaysInOneSegment() {
    // Strictly greater-than: exact-threshold gaps do not split.
    let words = [
        WordTiming(text: "a", startSeconds: 0.0, endSeconds: 0.5),
        WordTiming(text: "b", startSeconds: 1.5, endSeconds: 2.0),
    ]
    let segments = TranscriptGrouper.group(
        words: words, speaker: .you, pauseThresholdSeconds: 1.0
    )
    #expect(segments.count == 1)
    #expect(segments[0].text == "a b")
}

@Test func allSegmentsCarryTheSuppliedSpeaker() {
    let words = [
        WordTiming(text: "x", startSeconds: 0, endSeconds: 0.1),
        WordTiming(text: "y", startSeconds: 10, endSeconds: 10.1),
    ]
    let segments = TranscriptGrouper.group(words: words, speaker: .speaker(3))
    #expect(segments.allSatisfy { $0.speaker == .speaker(3) })
}
