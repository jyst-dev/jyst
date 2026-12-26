import Foundation
import Testing

@testable import JystCore

private func makeTempDir() -> URL {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("jyst-notewriter-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func makeFrontMatter(app: String = "Zoom", at date: Date = Date()) -> NoteWriter.FrontMatter
{
    NoteWriter.FrontMatter(
        date: date,
        durationMinutes: 42,
        app: app,
        speakers: ["You", "Speaker 1"],
        language: "en"
    )
}

@Test func writeCreatesANoteWithExpectedFilename() throws {
    let dir = makeTempDir()
    let writer = NoteWriter(notesDirectory: dir)
    var components = DateComponents()
    components.year = 2026
    components.month = 12
    components.day = 24
    components.hour = 10
    components.minute = 0
    let date = Calendar(identifier: .gregorian).date(from: components)!

    let note = try writer.write(frontMatter: makeFrontMatter(at: date), body: "## Transcript")
    #expect(note.filename.hasPrefix("Zoom - "))
    #expect(note.filename.hasSuffix(".md"))
    #expect(FileManager.default.fileExists(atPath: note.url.path))
}

@Test func noteFileIs0600() throws {
    let writer = NoteWriter(notesDirectory: makeTempDir())
    let note = try writer.write(frontMatter: makeFrontMatter(), body: "body")
    let attrs = try FileManager.default.attributesOfItem(atPath: note.url.path)
    let perms = attrs[.posixPermissions] as? NSNumber
    #expect(perms?.intValue == 0o600)
}

@Test func collisionsAppendNumericSuffix() throws {
    let dir = makeTempDir()
    let writer = NoteWriter(notesDirectory: dir)
    var components = DateComponents()
    components.year = 2026
    components.month = 12
    components.day = 24
    components.hour = 10
    components.minute = 0
    let date = Calendar(identifier: .gregorian).date(from: components)!

    let one = try writer.write(frontMatter: makeFrontMatter(at: date), body: "a")
    let two = try writer.write(frontMatter: makeFrontMatter(at: date), body: "b")
    let three = try writer.write(frontMatter: makeFrontMatter(at: date), body: "c")

    #expect(one.filename.hasSuffix(".md"))
    #expect(!one.filename.hasSuffix(" - 2.md"))
    #expect(two.filename.hasSuffix(" - 2.md"))
    #expect(three.filename.hasSuffix(" - 3.md"))
}

@Test func writtenFileContainsSpecCompliantFrontMatter() throws {
    let writer = NoteWriter(notesDirectory: makeTempDir())
    let note = try writer.write(
        frontMatter: makeFrontMatter(app: "Zoom"),
        body: "## Transcript\n"
    )
    let contents = try String(contentsOf: note.url)
    #expect(contents.hasPrefix("---\n"))
    #expect(contents.contains("format_version: 1"))
    #expect(contents.contains("duration_minutes: 42"))
    #expect(contents.contains("app: Zoom"))
    #expect(contents.contains("language: en"))
    #expect(contents.contains("speakers: [You, Speaker 1]"))
    #expect(contents.contains("## Transcript"))
}

@Test func backslashInFrontMatterValueIsEscapedForDoubleQuotedYAML() throws {
    let writer = NoteWriter(notesDirectory: makeTempDir())
    let fm = NoteWriter.FrontMatter(
        date: Date(),
        durationMinutes: 1,
        app: "Zoom\\test",
        speakers: ["You"],
        language: nil
    )
    let note = try writer.write(frontMatter: fm, body: "body")
    let contents = try String(contentsOf: note.url)
    // Backslash is doubled before the surrounding quotes are added, so
    // YAML parsers see "Zoom\\test" and read back the literal.
    #expect(contents.contains("app: \"Zoom\\\\test\""))
}

@Test func unsafeAppNameIsSanitizedInFilenameAndQuotedInFrontMatter() throws {
    let writer = NoteWriter(notesDirectory: makeTempDir())
    let fm = NoteWriter.FrontMatter(
        date: Date(),
        durationMinutes: 1,
        app: "Weird: \"app\" / name",
        speakers: ["You"],
        language: nil
    )
    let note = try writer.write(frontMatter: fm, body: "body")
    // Filenames: slashes and colons are stripped to `-`.
    #expect(!note.filename.contains("/"))
    #expect(!note.filename.contains(":"))
    // Frontmatter: the app string is preserved verbatim, only wrapped
    // in double quotes with embedded `"` doubled by `\"`. The filename
    // sanitizer does not reach back into YAML.
    let contents = try String(contentsOf: note.url)
    #expect(contents.contains("app: \"Weird: \\\"app\\\" / name\""))
    #expect(!contents.contains("language:"))  // nil language omitted
}

@Test func baseNameUsesSpecFilenameFormat() {
    var components = DateComponents()
    components.year = 2026
    components.month = 1
    components.day = 2
    components.hour = 3
    components.minute = 4
    let date = Calendar(identifier: .gregorian).date(from: components)!
    #expect(NoteWriter.baseName(app: "Teams", date: date) == "Teams - 2026-01-02 03-04")
}

@Test func sanitizeStripsControlCharsAndSeparators() {
    #expect(NoteWriter.sanitize("a/b\\c:d\0e") == "a-b-c-d-e")
    #expect(NoteWriter.sanitize("  trim  ") == "trim")
    #expect(NoteWriter.sanitize("hi\u{0001}bye") == "hibye")
}

@Test func writeAutoCreatesMissingNotesDirectory() throws {
    let dir = makeTempDir().appendingPathComponent("nested/deeper", isDirectory: true)
    let writer = NoteWriter(notesDirectory: dir)
    _ = try writer.write(frontMatter: makeFrontMatter(), body: "body")
    var isDir: ObjCBool = false
    #expect(FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir))
    #expect(isDir.boolValue)
}
