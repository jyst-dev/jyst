import Foundation

/// Resolves the default notes directory per SPEC §9.1
/// (`~/Documents/Jyst/`). Unlike `SessionStore`, this does not enforce
/// `0700` on the parent — users commonly point Jyst at a shared folder
/// like an Obsidian vault, and locking down `~/Documents/Jyst/` would
/// surprise them. Note-file permissions (`0600`) stay the enforced
/// invariant; see `NoteWriter`.
public enum NotesDirectory {
    public enum Error: Swift.Error, Equatable {
        case documentsUnavailable
    }

    public static func defaultPath() throws -> URL {
        let fm = FileManager.default
        guard
            let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
        else {
            throw Error.documentsUnavailable
        }
        return docs.appendingPathComponent("Jyst", isDirectory: true)
    }

    /// Creates `url` if it does not exist, with default parent
    /// permissions. Idempotent.
    public static func ensureExists(_ url: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }
}
