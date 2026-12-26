import Foundation

/// A single word with its wall-clock position inside a recording.
///
/// JystTranscription uses a local type rather than exposing
/// FluidAudio's `TokenTiming` / `WordTiming` so that the grouping
/// algorithm and its tests do not need to pull in the ASR engine.
public struct WordTiming: Sendable, Equatable {
    public let text: String
    public let startSeconds: TimeInterval
    public let endSeconds: TimeInterval

    public init(text: String, startSeconds: TimeInterval, endSeconds: TimeInterval) {
        self.text = text
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }
}
