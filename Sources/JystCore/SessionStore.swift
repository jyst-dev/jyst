import Foundation

/// Filesystem layout for recording sessions.
///
/// One store manages one root directory (default
/// `~/Library/Application Support/dev.jyst.Jyst/audio/`). Each session
/// owns a subdirectory containing `laneA.pcm` and `session.json`. The
/// store enforces `0700` on every directory it creates so other users
/// on the machine cannot list session IDs — individual audio files add
/// `0600` on top of that, enforced by whoever writes the file.
public struct SessionStore: Sendable {
    public let root: URL

    public init(root: URL) throws {
        self.root = root
        try Self.ensureDirectoryTree(root)
    }

    public static func defaultRoot() throws -> URL {
        let fm = FileManager.default
        guard
            let appSupport = fm.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first
        else {
            throw Error.applicationSupportUnavailable
        }
        return
            appSupport
            .appendingPathComponent("dev.jyst.Jyst", isDirectory: true)
            .appendingPathComponent("audio", isDirectory: true)
    }

    public func createSession(startedAt: Date = Date()) throws -> Session {
        let id = SessionID.make(now: startedAt)
        let dir = root.appendingPathComponent(id.rawValue, isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        return Session(id: id, directory: dir, startedAt: startedAt, endedAt: nil)
    }

    public func laneAURL(for session: Session) -> URL {
        session.directory.appendingPathComponent("laneA.pcm", isDirectory: false)
    }

    public func laneBURL(for session: Session) -> URL {
        session.directory.appendingPathComponent("laneB.pcm", isDirectory: false)
    }

    public func metadataURL(for session: Session) -> URL {
        session.directory.appendingPathComponent("session.json", isDirectory: false)
    }

    public func writeMetadata(_ metadata: SessionMetadata, for session: Session) throws {
        let url = metadataURL(for: session)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(metadata)

        // Write the file with 0600 from byte zero rather than
        // `Data.write(.atomic)` + `setAttributes` — the atomic-write
        // rename briefly exposes a 0644 file under its target name
        // (blocked today by the 0700 parent, but we want the file-level
        // invariant to hold regardless). Clear any prior leftover first
        // because `createFile` returns false if the path already exists.
        let fm = FileManager.default
        try? fm.removeItem(at: url)
        guard
            fm.createFile(
                atPath: url.path,
                contents: data,
                attributes: [.posixPermissions: 0o600]
            )
        else {
            throw Error.metadataWriteFailed(path: url.path)
        }
    }

    public func stop(_ session: Session, endedAt: Date = Date()) -> Session {
        Session(
            id: session.id,
            directory: session.directory,
            startedAt: session.startedAt,
            endedAt: endedAt
        )
    }

    public enum Error: Swift.Error, Equatable {
        case applicationSupportUnavailable
        case metadataWriteFailed(path: String)
    }

    /// Create `root` and the intermediate ancestors we own with `0700`.
    /// Ancestors that already exist (notably `~/Library/Application Support/`)
    /// are left alone — the user may have set their own permissions there.
    private static func ensureDirectoryTree(_ root: URL) throws {
        let fm = FileManager.default
        var toCreate: [URL] = []
        var cursor = root
        while !fm.fileExists(atPath: cursor.path) {
            toCreate.append(cursor)
            let parent = cursor.deletingLastPathComponent()
            guard parent.path != cursor.path else { break }
            cursor = parent
        }
        for dir in toCreate.reversed() {
            try fm.createDirectory(
                at: dir,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
        }
    }
}
