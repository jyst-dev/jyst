import Foundation

/// JSON sidecar that makes a `laneA.pcm` file self-describing: without it
/// a reader would have to guess sample rate, bit depth, and byte order.
/// Keys are snake_case for interchange with any future non-Swift reader.
/// `formatVersion` is reserved; bump it when the schema changes.
public struct SessionMetadata: Sendable, Equatable, Codable {
    public let formatVersion: Int
    public let sessionID: SessionID
    public let startedAt: Date
    public let endedAt: Date
    public let laneA: LaneAudio

    public init(
        formatVersion: Int = 1,
        sessionID: SessionID,
        startedAt: Date,
        endedAt: Date,
        laneA: LaneAudio
    ) {
        self.formatVersion = formatVersion
        self.sessionID = sessionID
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.laneA = laneA
    }

    public struct LaneAudio: Sendable, Equatable, Codable {
        public let path: String
        public let sampleRate: Int
        public let channels: Int
        public let bitDepth: Int
        public let byteOrder: ByteOrder
        public let encoding: Encoding
        public let bytesWritten: Int

        public init(
            path: String,
            sampleRate: Int,
            channels: Int,
            bitDepth: Int,
            byteOrder: ByteOrder,
            encoding: Encoding,
            bytesWritten: Int
        ) {
            self.path = path
            self.sampleRate = sampleRate
            self.channels = channels
            self.bitDepth = bitDepth
            self.byteOrder = byteOrder
            self.encoding = encoding
            self.bytesWritten = bytesWritten
        }
    }

    public enum ByteOrder: String, Sendable, Equatable, Codable {
        case littleEndian = "little_endian"
        case bigEndian = "big_endian"
    }

    public enum Encoding: String, Sendable, Equatable, Codable {
        case pcmInt = "pcm_int"
        case pcmFloat = "pcm_float"
    }

    enum CodingKeys: String, CodingKey {
        case formatVersion = "format_version"
        case sessionID = "session_id"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case laneA = "lane_a"
    }
}

extension SessionMetadata.LaneAudio {
    enum CodingKeys: String, CodingKey {
        case path
        case sampleRate = "sample_rate"
        case channels
        case bitDepth = "bit_depth"
        case byteOrder = "byte_order"
        case encoding
        case bytesWritten = "bytes_written"
    }
}
