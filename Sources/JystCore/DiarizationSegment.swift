import Foundation

/// One diarization segment: a time span attributed to a single
/// speaker by the diarization model, before any renaming.
///
/// JystCore defines this plain value type (no FluidAudio import) so
/// the `SpeakerLabeler` reducer and its unit tests can be exercised
/// without pulling in the ASR / diarization engine. `JystTranscription`
/// is the layer that constructs these from FluidAudio's Sortformer
/// output.
///
/// `rawSpeakerID` is whatever integer the model emits — not necessarily
/// 0- or 1-based, not necessarily contiguous, and not stable between
/// recordings. `SpeakerLabeler` renames these to a contiguous
/// `Speaker 1..N` by first-appearance order before building the
/// user-visible transcript.
public struct DiarizationSegment: Sendable, Hashable {
    public let startSeconds: TimeInterval
    public let endSeconds: TimeInterval
    public let rawSpeakerID: Int

    public init(startSeconds: TimeInterval, endSeconds: TimeInterval, rawSpeakerID: Int) {
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.rawSpeakerID = rawSpeakerID
    }
}
