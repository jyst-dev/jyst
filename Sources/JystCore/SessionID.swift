import Foundation

/// A time-sortable identifier for one recording session.
///
/// The rendered form is `YYYYMMDD-HHmmss-xxxxxx`, where the prefix is the
/// start instant in UTC and the suffix is the first six lowercase hex
/// characters of a UUID. UTC rather than the local timezone so that
/// lexicographic order over filesystem listings matches chronological
/// order across DST transitions and timezone changes.
public struct SessionID: Sendable, Hashable, CustomStringConvertible, Codable {
    public let rawValue: String

    public var description: String { rawValue }

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static func make(now: Date = Date()) -> SessionID {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let prefix = formatter.string(from: now)
        let suffix = UUID().uuidString.lowercased()
            .replacingOccurrences(of: "-", with: "")
            .prefix(6)
        return SessionID(rawValue: "\(prefix)-\(suffix)")
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.rawValue = try container.decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
