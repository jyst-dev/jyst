import Foundation
import Testing

@testable import JystCore

private func makeTempURL() -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("jyst-pcm-\(UUID().uuidString).pcm", isDirectory: false)
}

@Test func loadsLittleEndianInt16AsNormalizedFloats() throws {
    let url = makeTempURL()
    defer { try? FileManager.default.removeItem(at: url) }

    // 0, +32767 (≈ +1.0), -32768 (−1.0 exactly), 0 again.
    let samples: [Int16] = [0, 32_767, -32_768, 0]
    var data = Data()
    for s in samples {
        var le = s.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
    try data.write(to: url)

    let floats = try PCMLoader.loadInt16LE(from: url)
    #expect(floats.count == 4)
    #expect(floats[0] == 0)
    #expect(abs(floats[1] - (32_767.0 / 32_768.0)) < 0.0001)
    #expect(floats[2] == -1.0)
    #expect(floats[3] == 0)
}

@Test func zeroByteFileDoesNotTrap() throws {
    // Regression: Data.withUnsafeBytes on a zero-byte buffer returns
    // nil for baseAddress; the earlier force-unwrap would trap.
    let url = makeTempURL()
    defer { try? FileManager.default.removeItem(at: url) }
    try Data().write(to: url)
    #expect(try PCMLoader.loadInt16LE(from: url) == [])
}

@Test func emptyFileProducesEmptySamples() throws {
    let url = makeTempURL()
    defer { try? FileManager.default.removeItem(at: url) }
    try Data().write(to: url)

    let floats = try PCMLoader.loadInt16LE(from: url)
    #expect(floats.isEmpty)
}

@Test func oddByteCountThrows() throws {
    let url = makeTempURL()
    defer { try? FileManager.default.removeItem(at: url) }
    try Data([0x01, 0x02, 0x03]).write(to: url)

    do {
        _ = try PCMLoader.loadInt16LE(from: url)
        Issue.record("expected oddByteCount error")
    } catch PCMLoader.Error.oddByteCount(let path) {
        #expect(path == url.path)
    } catch {
        Issue.record("wrong error: \(error)")
    }
}

@Test func missingFileThrowsFileRead() throws {
    let url = URL(
        fileURLWithPath: "/nonexistent/\(UUID().uuidString).pcm", isDirectory: false
    )
    do {
        _ = try PCMLoader.loadInt16LE(from: url)
        Issue.record("expected fileRead error")
    } catch PCMLoader.Error.fileRead(let path) {
        #expect(path == url.path)
    } catch {
        Issue.record("wrong error: \(error)")
    }
}
