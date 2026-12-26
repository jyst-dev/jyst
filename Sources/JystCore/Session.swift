import Foundation

/// In-memory record of one recording session. Immutable; stopping a
/// session yields a new `Session` with `endedAt` set rather than
/// mutating in place.
public struct Session: Sendable, Equatable, Hashable {
    public let id: SessionID
    public let directory: URL
    public let startedAt: Date
    public let endedAt: Date?

    public init(id: SessionID, directory: URL, startedAt: Date, endedAt: Date? = nil) {
        self.id = id
        self.directory = directory
        self.startedAt = startedAt
        self.endedAt = endedAt
    }

    public var isActive: Bool { endedAt == nil }

    public var duration: TimeInterval? {
        guard let endedAt else { return nil }
        return endedAt.timeIntervalSince(startedAt)
    }
}
