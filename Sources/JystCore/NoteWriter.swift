import Foundation

/// Writes one Markdown note to disk under the configured notes
/// directory. Handles SPEC §9.1 filename convention
/// (`<App> - YYYY-MM-DD HH-mm.md`), SPEC §9.2 YAML frontmatter, and
/// filesystem-level collision de-duplication (` - 2`, ` - 3`, …).
public struct NoteWriter: Sendable {
    public let notesDirectory: URL

    public enum Error: Swift.Error, Equatable {
        case directoryUnwritable(path: String)
        case writeFailed(path: String)
    }

    public init(notesDirectory: URL) {
        self.notesDirectory = notesDirectory
    }

    public struct Note: Sendable, Equatable {
        public let url: URL
        public let filename: String
    }

    public struct FrontMatter: Sendable, Equatable {
        public let formatVersion: Int
        public let date: Date
        public let durationMinutes: Int
        public let app: String
        public let speakers: [String]
        public let language: String?

        public init(
            formatVersion: Int = 1,
            date: Date,
            durationMinutes: Int,
            app: String,
            speakers: [String],
            language: String?
        ) {
            self.formatVersion = formatVersion
            self.date = date
            self.durationMinutes = durationMinutes
            self.app = app
            self.speakers = speakers
            self.language = language
        }
    }

    public func write(frontMatter: FrontMatter, body: String) throws -> Note {
        try NotesDirectory.ensureExists(notesDirectory)

        let base = Self.sanitize(
            Self.baseName(
                app: frontMatter.app,
                date: frontMatter.date
            )
        )
        let targetFilename = Self.resolveUniqueFilename(
            in: notesDirectory, base: base
        )
        let target = notesDirectory.appendingPathComponent(
            targetFilename, isDirectory: false
        )

        let contents = Self.renderYAMLFrontMatter(frontMatter) + "\n" + body + "\n"
        let data = Data(contents.utf8)

        let fm = FileManager.default
        guard
            fm.createFile(
                atPath: target.path,
                contents: data,
                attributes: [.posixPermissions: 0o600]
            )
        else {
            throw Error.writeFailed(path: target.path)
        }

        return Note(url: target, filename: targetFilename)
    }

    // MARK: - Filename helpers

    /// `App - YYYY-MM-DD HH-mm` without extension, in the user's local
    /// timezone (SPEC §9.1 shows local date/time, not UTC).
    static func baseName(app: String, date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm"
        return "\(app) - \(formatter.string(from: date))"
    }

    /// Strip or replace characters the filesystem (or users) would hate:
    /// path separators, NULs, and control characters.
    static func sanitize(_ raw: String) -> String {
        var cleaned = raw
        for ch: Character in ["/", "\\", "\0", ":"] {
            cleaned = cleaned.replacingOccurrences(of: String(ch), with: "-")
        }
        cleaned = cleaned.unicodeScalars
            .filter { $0.value >= 0x20 }
            .map { Character($0) }
            .reduce(into: "") { $0.append($1) }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// If `<base>.md` already exists, try `<base> - 2.md`, ` - 3.md`, …
    /// until one is free. SPEC §9.1 locks this exact collision pattern.
    static func resolveUniqueFilename(in directory: URL, base: String) -> String {
        let fm = FileManager.default
        let firstTry = "\(base).md"
        if !fm.fileExists(atPath: directory.appendingPathComponent(firstTry).path) {
            return firstTry
        }
        var counter = 2
        while true {
            let candidate = "\(base) - \(counter).md"
            let candidateURL = directory.appendingPathComponent(candidate)
            if !fm.fileExists(atPath: candidateURL.path) {
                return candidate
            }
            counter += 1
        }
    }

    // MARK: - YAML frontmatter

    /// SPEC §9.2 format: flat scalars + simple lists only; keys fixed
    /// for format_version 1. Values are emitted bare where safe
    /// (alphanumeric names), quoted where YAML flow would otherwise
    /// misparse (anything with spaces, colons, hashes, etc.).
    static func renderYAMLFrontMatter(_ fm: FrontMatter) -> String {
        var lines: [String] = ["---"]
        lines.append("format_version: \(fm.formatVersion)")
        lines.append("date: \(isoDate(fm.date))")
        lines.append("start: \(isoDateTime(fm.date))")
        lines.append("duration_minutes: \(fm.durationMinutes)")
        lines.append("app: \(yamlScalar(fm.app))")
        lines.append("speakers: [\(fm.speakers.map(yamlScalar).joined(separator: ", "))]")
        if let language = fm.language {
            lines.append("language: \(yamlScalar(language))")
        }
        lines.append("---")
        return lines.joined(separator: "\n")
    }

    private static func yamlScalar(_ raw: String) -> String {
        // Emit a YAML double-quoted scalar when the value would break
        // flow style or be parsed as a non-string literal. Inside a
        // double-quoted scalar `\` starts an escape sequence, so a
        // literal `\` must become `\\` before `"` becomes `\"` — do
        // the backslash substitution first so the second pass does
        // not re-escape it. SPEC §9.2 keeps frontmatter to simple
        // scalars; this is defense against future free-form values.
        let needsQuoting =
            raw.isEmpty
            || raw.contains(":") || raw.contains("#") || raw.contains(",")
            || raw.contains("'") || raw.contains("\"") || raw.contains("[")
            || raw.contains("]") || raw.contains("{") || raw.contains("}")
            || raw.contains("\\")
            || raw.first?.isWhitespace == true
            || raw.last?.isWhitespace == true
        if needsQuoting {
            let escaped =
                raw
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }
        return raw
    }

    private static func isoDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func isoDateTime(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
