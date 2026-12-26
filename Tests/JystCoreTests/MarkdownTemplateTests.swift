import Testing

@testable import JystCore

private func makeContext(
    app: String = "Zoom",
    transcript: String = "transcript body"
) -> MarkdownTemplate.Context {
    MarkdownTemplate.Context(
        meetingDate: "2026-12-24",
        meetingTime: "10-00",
        durationMinutes: 42,
        app: app,
        language: "en",
        speakers: ["You", "Speaker 1"],
        transcript: transcript
    )
}

@Test func defaultTemplateMatchesSpecSection93Shape() {
    // SPEC §9.3 example heading: "Zoom - 2026-12-24 10-00".
    let rendered = MarkdownTemplate.default.render(makeContext())
    #expect(rendered.contains("# Zoom - 2026-12-24 10-00"))
    #expect(rendered.contains("## Transcript"))
    #expect(rendered.contains("transcript body"))
}

@Test func allSpecSection94VariablesAreSubstituted() {
    let template = MarkdownTemplate(
        source: """
            {APP}|{MEETING_DATE}|{MEETING_TIME}|{DURATION_MINUTES}|{LANGUAGE}|{SPEAKERS}|{TRANSCRIPT}
            """
    )
    let rendered = template.render(makeContext())
    #expect(rendered == "Zoom|2026-12-24|10-00|42|en|You, Speaker 1|transcript body")
}

@Test func unknownPlaceholdersAreLeftIntact() {
    // Non-§9.4 variables are passed through verbatim so a template that
    // uses a future variable degrades gracefully instead of erroring.
    let template = MarkdownTemplate(source: "{TITLE} / {APP}")
    let rendered = template.render(makeContext())
    #expect(rendered == "{TITLE} / Zoom")
}

@Test func repeatedPlaceholdersAreAllReplaced() {
    let template = MarkdownTemplate(source: "{APP} {APP}")
    let rendered = template.render(makeContext())
    #expect(rendered == "Zoom Zoom")
}

@Test func emptySpeakersListRendersAsEmptyString() {
    let template = MarkdownTemplate(source: "[{SPEAKERS}]")
    let context = MarkdownTemplate.Context(
        meetingDate: "d", meetingTime: "t", durationMinutes: 0,
        app: "a", language: "l", speakers: [], transcript: ""
    )
    #expect(template.render(context) == "[]")
}
