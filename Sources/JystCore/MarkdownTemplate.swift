import Foundation

/// SPEC §9.4 template substitution. v0.1.0 variables:
///   {MEETING_DATE}, {MEETING_TIME}, {DURATION_MINUTES}, {APP},
///   {LANGUAGE}, {SPEAKERS}, {TRANSCRIPT}.
///
/// Users will be able to point at a custom template file in a later PR
/// (SPEC §9.1 templates directory). Until then, `MarkdownTemplate.default`
/// renders the SPEC §9.3 default body. The template engine itself is
/// dumb substitution: no conditionals, no loops, no escaping — the
/// variables already come from known-good values, and the one value
/// that is user-controlled (the recording's "app" name) flows through
/// `app:` in the frontmatter the same way, so a hostile value is a
/// problem for both or for neither.
public struct MarkdownTemplate: Sendable {
    public let source: String

    public init(source: String) {
        self.source = source
    }

    public static let `default` = MarkdownTemplate(
        source: """
            # {APP} - {MEETING_DATE} {MEETING_TIME}

            ## Transcript
            {TRANSCRIPT}
            """
    )

    public struct Context: Sendable {
        public let meetingDate: String
        public let meetingTime: String
        public let durationMinutes: Int
        public let app: String
        public let language: String
        public let speakers: [String]
        public let transcript: String

        public init(
            meetingDate: String,
            meetingTime: String,
            durationMinutes: Int,
            app: String,
            language: String,
            speakers: [String],
            transcript: String
        ) {
            self.meetingDate = meetingDate
            self.meetingTime = meetingTime
            self.durationMinutes = durationMinutes
            self.app = app
            self.language = language
            self.speakers = speakers
            self.transcript = transcript
        }
    }

    public func render(_ context: Context) -> String {
        var output = source
        let replacements: [(String, String)] = [
            ("{MEETING_DATE}", context.meetingDate),
            ("{MEETING_TIME}", context.meetingTime),
            ("{DURATION_MINUTES}", String(context.durationMinutes)),
            ("{APP}", context.app),
            ("{LANGUAGE}", context.language),
            ("{SPEAKERS}", context.speakers.joined(separator: ", ")),
            ("{TRANSCRIPT}", context.transcript),
        ]
        for (placeholder, value) in replacements {
            output = output.replacingOccurrences(of: placeholder, with: value)
        }
        return output
    }
}
