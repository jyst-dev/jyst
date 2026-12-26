import Testing

@testable import JystAudio

@Test func currentReturnsAValidCase() {
    // The exact value depends on host TCC state; the test only asserts
    // the mapping returns one of the known cases and does not crash.
    let value = MicPermission.current()
    switch value {
    case .notDetermined, .denied, .authorized:
        break
    }
}

@Test func enumRemainsNonExhaustiveInRawComparisons() {
    #expect(MicPermission.authorized == .authorized)
    #expect(MicPermission.denied != .authorized)
    #expect(MicPermission.notDetermined != .denied)
}
