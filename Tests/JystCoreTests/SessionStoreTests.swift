import Foundation
import Testing

@testable import JystCore

private func makeTempRoot() -> URL {
    let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    return
        base
        .appendingPathComponent("jyst-tests-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("dev.jyst.Jyst", isDirectory: true)
        .appendingPathComponent("audio", isDirectory: true)
}

private func posixPermissions(of url: URL) throws -> Int {
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    return (attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

@Test func initCreatesRootWith0700() throws {
    let root = makeTempRoot()
    _ = try SessionStore(root: root)

    #expect(FileManager.default.fileExists(atPath: root.path))
    #expect(try posixPermissions(of: root) == 0o700)
    #expect(try posixPermissions(of: root.deletingLastPathComponent()) == 0o700)
}

@Test func initIsIdempotentOnExistingRoot() throws {
    let root = makeTempRoot()
    _ = try SessionStore(root: root)
    _ = try SessionStore(root: root)
    #expect(FileManager.default.fileExists(atPath: root.path))
}

@Test func createSessionLaysOutDirectoryWith0700() throws {
    let store = try SessionStore(root: makeTempRoot())
    let session = try store.createSession()

    #expect(FileManager.default.fileExists(atPath: session.directory.path))
    #expect(try posixPermissions(of: session.directory) == 0o700)
    #expect(session.directory.lastPathComponent == session.id.rawValue)
    #expect(session.isActive)
    #expect(session.endedAt == nil)
}

@Test func laneAURLAndMetadataURLSitInsideSessionDirectory() throws {
    let store = try SessionStore(root: makeTempRoot())
    let session = try store.createSession()

    #expect(store.laneAURL(for: session).lastPathComponent == "laneA.pcm")
    #expect(store.metadataURL(for: session).lastPathComponent == "session.json")
    #expect(
        store.laneAURL(for: session).deletingLastPathComponent() == session.directory
    )
}

@Test func writeMetadataWrites0600Json() throws {
    let store = try SessionStore(root: makeTempRoot())
    let started = Date(timeIntervalSince1970: 1_700_000_000)
    let ended = started.addingTimeInterval(42)
    let session = try store.createSession(startedAt: started)
    let metadata = SessionMetadata(
        sessionID: session.id,
        startedAt: started,
        endedAt: ended,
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

    try store.writeMetadata(metadata, for: session)
    let url = store.metadataURL(for: session)

    #expect(FileManager.default.fileExists(atPath: url.path))
    #expect(try posixPermissions(of: url) == 0o600)

    let data = try Data(contentsOf: url)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let decoded = try decoder.decode(SessionMetadata.self, from: data)
    #expect(decoded == metadata)
}

@Test func writtenMetadataUsesSnakeCaseKeys() throws {
    let store = try SessionStore(root: makeTempRoot())
    let session = try store.createSession()
    let metadata = SessionMetadata(
        sessionID: session.id,
        startedAt: session.startedAt,
        endedAt: session.startedAt.addingTimeInterval(1),
        laneA: SessionMetadata.LaneAudio(
            path: "laneA.pcm",
            sampleRate: 16_000,
            channels: 1,
            bitDepth: 16,
            byteOrder: .littleEndian,
            encoding: .pcmInt,
            bytesWritten: 0
        )
    )
    try store.writeMetadata(metadata, for: session)

    let json = try String(contentsOf: store.metadataURL(for: session), encoding: .utf8)
    #expect(json.contains("\"format_version\" : 1"))
    #expect(json.contains("\"session_id\""))
    #expect(json.contains("\"started_at\""))
    #expect(json.contains("\"ended_at\""))
    #expect(json.contains("\"lane_a\""))
    #expect(json.contains("\"sample_rate\" : 16000"))
    #expect(json.contains("\"byte_order\" : \"little_endian\""))
    #expect(json.contains("\"encoding\" : \"pcm_int\""))
}

@Test func stopReturnsSessionWithEndedAtSet() throws {
    let store = try SessionStore(root: makeTempRoot())
    let session = try store.createSession()
    let endedAt = session.startedAt.addingTimeInterval(13)
    let stopped = store.stop(session, endedAt: endedAt)

    #expect(stopped.id == session.id)
    #expect(stopped.directory == session.directory)
    #expect(stopped.startedAt == session.startedAt)
    #expect(stopped.endedAt == endedAt)
    #expect(stopped.duration == 13)
    #expect(!stopped.isActive)
}

@Test func twoSessionsDoNotCollide() throws {
    let store = try SessionStore(root: makeTempRoot())
    let a = try store.createSession()
    let b = try store.createSession()
    #expect(a.id != b.id)
    #expect(a.directory != b.directory)
}
