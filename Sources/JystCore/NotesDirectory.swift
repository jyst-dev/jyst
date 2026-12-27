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

    /// UserDefaults key that stores the user-chosen notes folder as
    /// an absolute path. When set, `configuredPath()` returns that
    /// URL instead of the `~/Documents/Jyst` default. The bare key
    /// matches the domain-scoped storage pattern the rest of the
    /// app uses.
    public static let configuredPathKey = "notesFolder"

    /// SPEC §9.1 default — `~/Documents/Jyst/`. Independent of the
    /// user's override so tests and migrations can still reason
    /// about the canonical path.
    public static func defaultPath() throws -> URL {
        let fm = FileManager.default
        guard
            let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
        else {
            throw Error.documentsUnavailable
        }
        return docs.appendingPathComponent("Jyst", isDirectory: true)
    }

    /// The folder Jyst should actually write notes into: the user's
    /// chosen folder from the Getting Started window if one is
    /// persisted, otherwise the SPEC §9.1 default. All production
    /// code paths (NoteWriter, RecordingCoordinator) go through this.
    public static func configuredPath() throws -> URL {
        if let path = UserDefaults.standard.string(forKey: configuredPathKey),
            !path.isEmpty
        {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return try defaultPath()
    }

    /// Persists the user's chosen folder. Clears the key when `nil`
    /// so a future launch falls back to the SPEC default.
    public static func setConfiguredPath(_ url: URL?) {
        if let url {
            UserDefaults.standard.set(url.path, forKey: configuredPathKey)
        } else {
            UserDefaults.standard.removeObject(forKey: configuredPathKey)
        }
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
