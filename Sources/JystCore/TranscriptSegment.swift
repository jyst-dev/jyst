import Foundation

/// One line of a transcript: a span of audio attributed to one speaker.
/// Times are seconds from the start of the recording, not wall-clock.
public struct TranscriptSegment: Sendable, Hashable {
    public let startSeconds: TimeInterval
    public let endSeconds: TimeInterval
    public let text: String
    public let speaker: Speaker

    public init(
        startSeconds: TimeInterval,
        endSeconds: TimeInterval,
        text: String,
        speaker: Speaker
    ) {
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.text = text
        self.speaker = speaker
    }

    /// Lane A segments always carry `.you`. Lane B segments arrive from
    /// Sortformer as `.speaker(n)` with 1-based indices. Later PRs may
    /// let the user rename a speaker directly in the Markdown file; the
    /// in-memory representation stays stable regardless.
    public enum Speaker: Sendable, Hashable {
        case you
        case speaker(Int)

        public var displayName: String {
            switch self {
            case .you: return "You"
            case .speaker(let index): return "Speaker \(index)"
            }
        }
    }
}
