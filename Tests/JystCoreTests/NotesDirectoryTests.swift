import Foundation
import Testing

@testable import JystCore

@Test func defaultPathPointsAtDocumentsJyst() throws {
    let path = try NotesDirectory.defaultPath()
    #expect(path.lastPathComponent == "Jyst")
    #expect(path.deletingLastPathComponent().lastPathComponent == "Documents")
}

@Test func ensureExistsIsIdempotent() throws {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("jyst-notes-dir-\(UUID().uuidString)", isDirectory: true)

    try NotesDirectory.ensureExists(dir)
    #expect(FileManager.default.fileExists(atPath: dir.path))

    // Second call must not throw and must leave the directory in place.
    try NotesDirectory.ensureExists(dir)
    #expect(FileManager.default.fileExists(atPath: dir.path))
}

@Test func ensureExistsCreatesIntermediateDirectories() throws {
    let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("jyst-nested-\(UUID().uuidString)", isDirectory: true)
    let nested = base.appendingPathComponent("a/b/c", isDirectory: true)

    try NotesDirectory.ensureExists(nested)
    #expect(FileManager.default.fileExists(atPath: nested.path))
}
