import Foundation
import Testing

@testable import JystCore

private func makeMetadata() -> SessionMetadata {
    SessionMetadata(
        sessionID: SessionID(rawValue: "20261226-120000-abcdef")!,
        startedAt: Date(timeIntervalSince1970: 1_700_000_000),
        endedAt: Date(timeIntervalSince1970: 1_700_000_042),
        laneA: SessionMetadata.LaneAudio(
            path: "laneA.pcm",
            sampleRate: 16_000,
            channels: 1,
            bitDepth: 16,
            byteOrder: .littleEndian,
            encoding: .pcmInt,
            bytesWritten: 32_000 * 42
        )
    )
}

@Test func metadataCodableRoundTrip() throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    let original = makeMetadata()
    let data = try encoder.encode(original)
    let decoded = try decoder.decode(SessionMetadata.self, from: data)
    #expect(decoded == original)
}

@Test func bigEndianAndFloatEncodeAsSpecifiedStrings() throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let variant = SessionMetadata(
        sessionID: SessionID(rawValue: "20261226-120000-abcdef")!,
        startedAt: Date(timeIntervalSince1970: 0),
        endedAt: Date(timeIntervalSince1970: 1),
        laneA: SessionMetadata.LaneAudio(
            path: "laneA.pcm",
            sampleRate: 48_000,
            channels: 2,
            bitDepth: 32,
            byteOrder: .bigEndian,
            encoding: .pcmFloat,
            bytesWritten: 0
        )
    )
    let json = String(decoding: try encoder.encode(variant), as: UTF8.self)
    #expect(json.contains("\"big_endian\""))
    #expect(json.contains("\"pcm_float\""))
}

@Test func laneBCodableRoundTrip() throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    let original = SessionMetadata(
        sessionID: SessionID(rawValue: "20261226-120000-abcdef")!,
        startedAt: Date(timeIntervalSince1970: 1_700_000_000),
        endedAt: Date(timeIntervalSince1970: 1_700_000_042),
        laneA: SessionMetadata.LaneAudio(
            path: "laneA.pcm",
            sampleRate: 16_000,
            channels: 1,
            bitDepth: 16,
            byteOrder: .littleEndian,
            encoding: .pcmInt,
            bytesWritten: 32_000 * 42
        ),
        laneB: SessionMetadata.LaneAudio(
            path: "laneB.pcm",
            sampleRate: 16_000,
            channels: 1,
            bitDepth: 32,
            byteOrder: .littleEndian,
            encoding: .pcmFloat,
            bytesWritten: 64_000 * 42
        )
    )
    let data = try encoder.encode(original)
    let decoded = try decoder.decode(SessionMetadata.self, from: data)
    #expect(decoded == original)
    #expect(decoded.laneB != nil)
    #expect(decoded.laneB?.encoding == .pcmFloat)
}

@Test func decodesLegacyPayloadWithoutLaneB() throws {
    // Guards the SessionMetadata header's promise that pre-Lane-B
    // session.json files (written at format_version 1 before Lane
    // B existed) still decode cleanly. Swift's synthesized
    // `decodeIfPresent` makes this work today; a future hand-written
    // `init(from:)` could regress it silently.
    let payload = """
        {
          "format_version": 1,
          "session_id": "20261226-120000-abcdef",
          "started_at": "2023-11-14T22:13:20Z",
          "ended_at": "2023-11-14T22:14:02Z",
          "lane_a": {
            "path": "laneA.pcm",
            "sample_rate": 16000,
            "channels": 1,
            "bit_depth": 16,
            "byte_order": "little_endian",
            "encoding": "pcm_int",
            "bytes_written": 1344000
          }
        }
        """
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let decoded = try decoder.decode(
        SessionMetadata.self, from: Data(payload.utf8)
    )
    #expect(decoded.laneB == nil)
    #expect(decoded.laneA.sampleRate == 16_000)
    #expect(decoded.formatVersion == 1)
}

@Test func laneBAbsenceEncodesAsOmittedKey() throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let json = String(decoding: try encoder.encode(makeMetadata()), as: UTF8.self)
    #expect(!json.contains("\"lane_b\""))
}

@Test func unknownKeysAreIgnoredForForwardCompat() throws {
    let payload = """
        {
          "format_version": 1,
          "session_id": "20261226-120000-abcdef",
          "started_at": "2023-11-14T22:13:20Z",
          "ended_at": "2023-11-14T22:14:02Z",
          "future_key_we_do_not_know": {"nested": true},
          "lane_a": {
            "path": "laneA.pcm",
            "sample_rate": 16000,
            "channels": 1,
            "bit_depth": 16,
            "byte_order": "little_endian",
            "encoding": "pcm_int",
            "bytes_written": 1344000,
            "another_future_key": [1, 2, 3]
          }
        }
        """
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let decoded = try decoder.decode(
        SessionMetadata.self, from: Data(payload.utf8)
    )
    #expect(decoded.formatVersion == 1)
    #expect(decoded.laneA.sampleRate == 16_000)
}
