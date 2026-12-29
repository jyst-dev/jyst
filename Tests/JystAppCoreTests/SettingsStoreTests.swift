// Typed-wrapper + clamping tests for SettingsStore.
//
// Each test uses an isolated `UserDefaults` suite so a stale value
// from one test (or from the real user's defaults) cannot leak into
// another. Covers: default fallback when a key is absent,
// persistence round-trip, clearing a key, and the clamp behaviour
// on the two integer settings (stop-after-silence choices and the
// call-detected timeout range).

import Foundation
import JystAppCore
import Testing

@MainActor
@Suite("SettingsStore")
struct SettingsStoreTests {
    private static func freshStore(name: String = #function) -> SettingsStore {
        let defaults = UserDefaults(suiteName: "SettingsStoreTests.\(name)")!
        defaults.removePersistentDomain(forName: "SettingsStoreTests.\(name)")
        return SettingsStore(defaults: defaults)
    }

    // MARK: - Mic device UID

    @Test func micDeviceUIDDefaultsToNil() {
        let store = Self.freshStore()
        #expect(store.micDeviceUID == nil)
    }

    @Test func micDeviceUIDRoundTrip() {
        let store = Self.freshStore()
        store.micDeviceUID = "BuiltInMicrophoneDevice"
        #expect(store.micDeviceUID == "BuiltInMicrophoneDevice")
    }

    @Test func micDeviceUIDNilClearsKey() {
        let store = Self.freshStore()
        store.micDeviceUID = "SomeUID"
        store.micDeviceUID = nil
        #expect(store.micDeviceUID == nil)
    }

    @Test func micDeviceUIDEmptyStringTreatedAsNil() {
        let store = Self.freshStore()
        store.micDeviceUID = ""
        #expect(store.micDeviceUID == nil)
    }

    // MARK: - Start automatically on call

    @Test func startAutomaticallyOnCallDefaultsToFalse() {
        let store = Self.freshStore()
        #expect(store.startAutomaticallyOnCall == false)
    }

    @Test func startAutomaticallyOnCallRoundTrip() {
        let store = Self.freshStore()
        store.startAutomaticallyOnCall = true
        #expect(store.startAutomaticallyOnCall == true)
    }

    // MARK: - Stop after silence (clamping)

    @Test func stopAfterSilenceDefaultsTo60() {
        let store = Self.freshStore()
        #expect(store.stopAfterSilenceSeconds == 60)
    }

    @Test func stopAfterSilenceAcceptsMenuChoices() {
        let store = Self.freshStore()
        for choice in SettingsStore.stopAfterSilenceChoices {
            store.stopAfterSilenceSeconds = choice
            #expect(store.stopAfterSilenceSeconds == choice)
        }
    }

    @Test func stopAfterSilenceClampsInvalidWrites() {
        let store = Self.freshStore()
        // Hand-edited garbage snaps to the nearest menu value; on a
        // tie the smaller wins (ships a tighter stop, not a looser).
        store.stopAfterSilenceSeconds = 45  // equidistant 30/60 → 30
        #expect(store.stopAfterSilenceSeconds == 30)

        store.stopAfterSilenceSeconds = 200  // closer to 120 than 300
        #expect(store.stopAfterSilenceSeconds == 120)

        store.stopAfterSilenceSeconds = 10000  // above max → 300
        #expect(store.stopAfterSilenceSeconds == 300)
    }

    // MARK: - Call-detected timeout (range clamp)

    @Test func callDetectedTimeoutDefaultsTo30() {
        let store = Self.freshStore()
        #expect(store.callDetectedTimeoutSeconds == 30)
    }

    @Test func callDetectedTimeoutClampsToRange() {
        let store = Self.freshStore()
        store.callDetectedTimeoutSeconds = 1
        #expect(store.callDetectedTimeoutSeconds == 5)  // lower bound

        store.callDetectedTimeoutSeconds = 9999
        #expect(store.callDetectedTimeoutSeconds == 300)  // upper bound
    }

    // MARK: - SAR outcome

    @Test func sarOutcomeDefaultsToNil() {
        let store = Self.freshStore()
        #expect(store.lastKnownSARStatus == nil)
    }

    @Test func sarOutcomeRoundTrips() {
        let store = Self.freshStore()
        store.lastKnownSARStatus = .allowed
        #expect(store.lastKnownSARStatus == .allowed)
        store.lastKnownSARStatus = .denied
        #expect(store.lastKnownSARStatus == .denied)
        store.lastKnownSARStatus = nil
        #expect(store.lastKnownSARStatus == nil)
    }
}

@Suite("PermissionDiagnostics")
struct PermissionDiagnosticsTests {
    @Test func micStatusMapping() {
        #expect(
            PermissionDiagnostics.micStatus(fromAuthorizationStatus: .authorized)
                == .allowed)
        #expect(
            PermissionDiagnostics.micStatus(fromAuthorizationStatus: .denied)
                == .notAllowed)
        #expect(
            PermissionDiagnostics.micStatus(fromAuthorizationStatus: .notDetermined)
                == .notCheckedYet)
    }

    @Test func sarStatusMapping() {
        #expect(PermissionDiagnostics.sarStatus(fromLastOutcome: .allowed) == .allowed)
        #expect(PermissionDiagnostics.sarStatus(fromLastOutcome: .denied) == .notAllowed)
        #expect(PermissionDiagnostics.sarStatus(fromLastOutcome: nil) == .notCheckedYet)
    }
}
