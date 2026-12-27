import Foundation
import Testing

@testable import JystCore

@Test func emptyTranscriptIsEmpty() {
    let transcript = Transcript()
    #expect(transcript.isEmpty)
    #expect(transcript.speakers.isEmpty)
    #expect(transcript.durationSeconds == 0)
    #expect(transcript.markdownBody().isEmpty)
}

@Test func transcriptWithOnlyWhitespaceIsConsideredEmpty() {
    let transcript = Transcript(segments: [
        TranscriptSegment(startSeconds: 0, endSeconds: 1, text: "   ", speaker: .you),
        TranscriptSegment(startSeconds: 1, endSeconds: 2, text: "\n", speaker: .you),
    ])
    #expect(transcript.isEmpty)
}

@Test func speakersAreUniqueAndOrderedByFirstAppearance() {
    let transcript = Transcript(segments: [
        TranscriptSegment(startSeconds: 0, endSeconds: 1, text: "a", speaker: .speaker(2)),
        TranscriptSegment(startSeconds: 1, endSeconds: 2, text: "b", speaker: .you),
        TranscriptSegment(startSeconds: 2, endSeconds: 3, text: "c", speaker: .speaker(2)),
        TranscriptSegment(startSeconds: 3, endSeconds: 4, text: "d", speaker: .speaker(1)),
    ])
    #expect(transcript.speakers == [.speaker(2), .you, .speaker(1)])
}

@Test func speakerDisplayNamesMatchSpecSection9() {
    #expect(TranscriptSegment.Speaker.you.displayName == "You")
    #expect(TranscriptSegment.Speaker.speaker(1).displayName == "Speaker 1")
    #expect(TranscriptSegment.Speaker.speaker(12).displayName == "Speaker 12")
}

@Test func markdownBodyIsFormattedPerSpecSection93() {
    let transcript = Transcript(segments: [
        TranscriptSegment(
            startSeconds: 0, endSeconds: 4, text: "Hey everyone.", speaker: .you
        ),
        TranscriptSegment(
            startSeconds: 4, endSeconds: 8, text: "Hi!", speaker: .speaker(1)
        ),
    ])
    let body = transcript.markdownBody()
    #expect(body.contains("**[00:00:00] You:** Hey everyone."))
    #expect(body.contains("**[00:00:04] Speaker 1:** Hi!"))
}

@Test func markdownBodyUsesHHMMSSAcrossHourBoundaries() {
    let transcript = Transcript(segments: [
        TranscriptSegment(startSeconds: 3_601, endSeconds: 3_602, text: "x", speaker: .you)
    ])
    #expect(transcript.markdownBody().contains("[01:00:01]"))
}

@Test func markdownBodySkipsWhitespaceOnlySegments() {
    let transcript = Transcript(segments: [
        TranscriptSegment(startSeconds: 0, endSeconds: 1, text: "   ", speaker: .you),
        TranscriptSegment(startSeconds: 1, endSeconds: 2, text: "Hi.", speaker: .you),
    ])
    let lines = transcript.markdownBody().split(separator: "\n\n")
    #expect(lines.count == 1)
    #expect(lines[0].contains("Hi."))
}

@Test func durationIsEndOfLastSegment() {
    let transcript = Transcript(segments: [
        TranscriptSegment(startSeconds: 0, endSeconds: 10, text: "a", speaker: .you),
        TranscriptSegment(startSeconds: 10, endSeconds: 25.5, text: "b", speaker: .you),
    ])
    #expect(transcript.durationSeconds == 25.5)
}

// MARK: - Transcript.merged

@Test func mergedInterleavesByStartSeconds() {
    let laneA = Transcript(segments: [
        TranscriptSegment(startSeconds: 0, endSeconds: 2, text: "A1", speaker: .you),
        TranscriptSegment(startSeconds: 5, endSeconds: 7, text: "A2", speaker: .you),
    ])
    let laneB = Transcript(segments: [
        TranscriptSegment(startSeconds: 2, endSeconds: 4, text: "B1", speaker: .speaker(1)),
        TranscriptSegment(startSeconds: 7, endSeconds: 9, text: "B2", speaker: .speaker(1)),
    ])
    let merged = Transcript.merged([laneA, laneB])
    #expect(merged.segments.map(\.text) == ["A1", "B1", "A2", "B2"])
}

@Test func mergedIsStableForEqualStartSeconds() {
    let laneA = Transcript(segments: [
        TranscriptSegment(startSeconds: 5, endSeconds: 7, text: "A at 5", speaker: .you)
    ])
    let laneB = Transcript(segments: [
        TranscriptSegment(
            startSeconds: 5, endSeconds: 8, text: "B at 5", speaker: .speaker(1))
    ])
    // Callers pass [laneA, laneB] so a tie favors You first.
    let merged = Transcript.merged([laneA, laneB])
    #expect(merged.segments.map(\.text) == ["A at 5", "B at 5"])
}

@Test func mergedWithEmptyLaneReturnsOtherLane() {
    let laneA = Transcript(segments: [
        TranscriptSegment(startSeconds: 0, endSeconds: 2, text: "only", speaker: .you)
    ])
    let merged = Transcript.merged([laneA, Transcript()])
    #expect(merged.segments.count == 1)
    #expect(merged.segments[0].text == "only")
}

@Test func mergedOfEmptyInputIsEmpty() {
    #expect(Transcript.merged([]).isEmpty)
    #expect(Transcript.merged([Transcript(), Transcript()]).isEmpty)
}
