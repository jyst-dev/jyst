import Foundation

/// The ordered output of the ASR + diarization pipeline. Segments are
/// expected to be in chronological order and non-overlapping across
/// speakers, matching SPEC §7 "per-lane timestamps are merged into a
/// single chronological transcript."
public struct Transcript: Sendable, Hashable {
    public let segments: [TranscriptSegment]

    public init(segments: [TranscriptSegment] = []) {
        self.segments = segments
    }

    /// `true` when there are no segments or every segment is empty
    /// whitespace. SPEC §6.3 treats a no-speech capture as discardable;
    /// callers use this signal to render the "Nothing recorded" state.
    public var isEmpty: Bool {
        segments.allSatisfy {
            $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Unique speakers in the order they first appear. Suitable for the
    /// `speakers:` YAML frontmatter row (SPEC §9.2).
    public var speakers: [TranscriptSegment.Speaker] {
        var seen: Set<TranscriptSegment.Speaker> = []
        var ordered: [TranscriptSegment.Speaker] = []
        for segment in segments {
            if seen.insert(segment.speaker).inserted {
                ordered.append(segment.speaker)
            }
        }
        return ordered
    }

    /// Transcript duration in seconds, defined as the end time of the
    /// final non-empty segment. Falls back to zero when the transcript
    /// is empty.
    public var durationSeconds: TimeInterval {
        segments.last?.endSeconds ?? 0
    }

    /// Renders the transcript body per SPEC §9.3: one line per non-empty
    /// segment, prefixed with `**[HH:MM:SS] Speaker:**`, separated by
    /// blank lines so Markdown readers show them as paragraphs.
    public func markdownBody() -> String {
        segments
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { segment in
                let timestamp = Self.formatTimestamp(segment.startSeconds)
                return "**[\(timestamp)] \(segment.speaker.displayName):** \(segment.text)"
            }
            .joined(separator: "\n\n")
    }

    private static func formatTimestamp(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let s = total % 60
        let m = (total / 60) % 60
        let h = total / 3_600
        return String(format: "%02d:%02d:%02d", h, m, s)
    }
}
