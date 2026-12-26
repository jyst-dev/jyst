import Foundation
import Testing

@testable import JystCore

@Test func sessionIDFormatMatchesSpec() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)  // 2023-11-14 22:13:20 UTC
    let id = SessionID.make(now: now)
    let regex = try! NSRegularExpression(
        pattern: #"^\d{8}-\d{6}-[0-9a-f]{6}$"#
    )
    let range = NSRange(id.rawValue.startIndex..., in: id.rawValue)
    #expect(regex.firstMatch(in: id.rawValue, range: range) != nil)
    #expect(id.rawValue.hasPrefix("20231114-221320-"))
}

@Test func sessionIDsAreUniqueAtTheSameInstant() {
    let now = Date()
    let ids = (0..<64).map { _ in SessionID.make(now: now) }
    #expect(Set(ids).count == ids.count)
}

@Test func sessionIDsSortChronologicallyByLexicographicOrder() {
    let early = SessionID.make(now: Date(timeIntervalSince1970: 1_700_000_000))
    let later = SessionID.make(now: Date(timeIntervalSince1970: 1_800_000_000))
    #expect(early.rawValue < later.rawValue)
}

@Test func sessionIDPrefixIsInUTCNotLocalTime() {
    let now = Date(timeIntervalSince1970: 0)  // 1970-01-01 00:00:00 UTC
    let id = SessionID.make(now: now)
    #expect(id.rawValue.hasPrefix("19700101-000000-"))
}

@Test func sessionIDCodableRoundTrips() throws {
    let original = SessionID.make()
    let data = try JSONEncoder().encode(original)
    let decoded = try JSONDecoder().decode(SessionID.self, from: data)
    #expect(decoded == original)
}

@Test func sessionIDEncodesAsBareString() throws {
    let id = SessionID(rawValue: "20261226-120000-abcdef")!
    let data = try JSONEncoder().encode(id)
    let json = String(decoding: data, as: UTF8.self)
    #expect(json == "\"20261226-120000-abcdef\"")
}

@Test func sessionIDRejectsIllFormedRawValues() {
    #expect(SessionID(rawValue: "") == nil)
    #expect(SessionID(rawValue: "20261226-120000-ABCDEF") == nil)  // uppercase hex
    #expect(SessionID(rawValue: "20261226-120000-abcde") == nil)  // 5 hex chars
    #expect(SessionID(rawValue: "20261226-120000-abcdefg") == nil)  // trailing char
    #expect(SessionID(rawValue: "../etc/passwd") == nil)
    #expect(SessionID(rawValue: "20261226_120000_abcdef") == nil)  // wrong separator
}

@Test func sessionIDDecodeRejectsIllFormedPayload() {
    let decoder = JSONDecoder()
    #expect(throws: DecodingError.self) {
        try decoder.decode(SessionID.self, from: Data("\"../etc\"".utf8))
    }
}
