// SPEC §6.5 input-device picker.
//
// The HFP trigger: macOS forces a BT headset into HFP (narrowband + half-duplex)
// when an app opens the *same* BT device's input stream while it is currently
// acting as the system output. This ruins Lane A quality AND zeros out Lane B
// — [[project-lane-b-smoke-test]] trap 3.
//
// SPEC §6.5 narrower rule (this PR):
//   If the system default input is the same device UID as the system default
//   output AND that device is a BT headset, prefer a non-BT input:
//     1. built-in microphone (any device with transport == .builtIn)
//     2. USB microphone
//     3. aggregate / virtual (last resort)
//   If no non-BT input exists (e.g. headless Mac with only AirPods), log a
//   SPEC §6.4 diagnostic and accept HFP rather than fail Start.
//
// Narrower than the original "always prefer built-in when BT is output":
//   - Doesn't trample a user's USB mic (Blue Yeti + AirPods — Yeti kept).
//   - Only acts when the HFP trigger is physically present (same device UID
//     for input + output), not just "BT is anywhere in the chain".
//   - Headless Mac (Mac mini / Studio / Pro) with no built-in isn't a Start
//     failure; we accept HFP and leave a diagnostic so the user has a
//     record of why Lane A sounds narrowband.
//
// This module is pure: it takes already-enumerated devices and returns a
// decision. CoreAudio I/O lives in `AudioRouteDetection`. Credit: the
// ranked-fallback pattern is adapted from r3dbars/transcripted's
// `MeetingInputDeviceSelectionPolicy` (MIT), narrowed for our rule.

import CoreAudio
import Foundation

public enum MicDeviceSelection {
    public enum Reason: String, Sendable, Equatable {
        /// Default input is not a BT headset companion to the output; no
        /// override needed.
        case defaultIsSafe
        /// Default input would trigger HFP; switched to a non-BT fallback.
        case preferredBuiltInForBluetoothHeadset
        /// Default input would trigger HFP but there's no non-BT fallback
        /// (headless Mac with only BT input). Recording proceeds on the
        /// default device — Lane A will be HFP quality. SPEC §6.4
        /// diagnostic logged at the call site.
        case noBuiltInFallbackAvailable
    }

    public struct Selection: Sendable, Equatable {
        public let defaultInput: AudioRouteDetection.Device
        public let selectedInput: AudioRouteDetection.Device
        public let reason: Reason

        public var didOverrideDefault: Bool {
            defaultInput.id != selectedInput.id
        }

        public init(
            defaultInput: AudioRouteDetection.Device,
            selectedInput: AudioRouteDetection.Device,
            reason: Reason
        ) {
            self.defaultInput = defaultInput
            self.selectedInput = selectedInput
            self.reason = reason
        }
    }

    /// Picks the input device to record Lane A from. Pure — no CoreAudio I/O.
    /// Pass the already-enumerated route via `AudioRouteDetection`.
    public static func select(
        defaultInput: AudioRouteDetection.Device,
        defaultOutput: AudioRouteDetection.Device?,
        availableInputs: [AudioRouteDetection.Device]
    ) -> Selection {
        guard
            shouldAvoidBluetoothHeadsetInput(
                defaultInput: defaultInput,
                defaultOutput: defaultOutput
            )
        else {
            return Selection(
                defaultInput: defaultInput,
                selectedInput: defaultInput,
                reason: .defaultIsSafe
            )
        }

        let fallback =
            availableInputs
            .filter { $0.id != defaultInput.id }
            .filter { !isBluetoothHeadset($0) }
            .sorted { rank(for: $0) < rank(for: $1) }
            .first

        guard let fallback else {
            return Selection(
                defaultInput: defaultInput,
                selectedInput: defaultInput,
                reason: .noBuiltInFallbackAvailable
            )
        }

        return Selection(
            defaultInput: defaultInput,
            selectedInput: fallback,
            reason: .preferredBuiltInForBluetoothHeadset
        )
    }

    // MARK: - Internals

    /// The precise HFP trigger: default input and default output are the
    /// same device UID, and that device is a BT headset.
    ///
    /// Secondary heuristics that keep the picker useful when the output
    /// side is unknown (fresh boot, no output device enumerable): if the
    /// default input is BT and we can't see the output pairing, assume the
    /// worst and swap — a false positive (BT mic + non-BT output) only
    /// costs the user the preferred mic, which is annoying but not
    /// data-losing; a false negative (BT mic = BT output but we missed the
    /// link) costs them narrowband audio for the whole meeting.
    static func shouldAvoidBluetoothHeadsetInput(
        defaultInput: AudioRouteDetection.Device,
        defaultOutput: AudioRouteDetection.Device?
    ) -> Bool {
        guard isBluetoothHeadset(defaultInput) else { return false }
        guard let defaultOutput else { return true }
        if defaultInput.uid == defaultOutput.uid { return true }
        if defaultInput.id == defaultOutput.id { return true }
        if isBluetoothHeadset(defaultOutput) { return true }
        if defaultInput.name.caseInsensitiveCompare(defaultOutput.name) == .orderedSame {
            return true
        }
        return false
    }

    /// A BT transport is the ground truth; we only fall back to the name
    /// heuristic for transports CoreAudio tags as `.other` / `.aggregate`
    /// / `.virtual`, where some quirky adapters hide the real transport.
    /// `.builtIn` and `.usb` are trusted as-is — a USB mic named "Bluetooth
    /// Yeti" would not be detected as a headset by this check, which is
    /// correct.
    static func isBluetoothHeadset(_ device: AudioRouteDetection.Device) -> Bool {
        switch device.transport {
        case .bluetooth, .bluetoothLE:
            return true
        case .builtIn, .usb, .continuity:
            return false
        case .aggregate, .virtual, .other:
            let lowered = device.name.lowercased()
            let btKeywords = [
                "airpod", "bluetooth", "beats", "buds", "earbud",
                "headset", "hands-free", "hfp",
            ]
            return btKeywords.contains { lowered.contains($0) }
        }
    }

    /// Lower rank = preferred fallback. Built-in beats USB beats aggregate.
    /// Within each transport tier, name-matching on "microphone" / "mic"
    /// picks the actual mic over a headphone companion (rare but happens
    /// on aggregates).
    static func rank(for device: AudioRouteDetection.Device) -> Int {
        let name = device.name.lowercased()
        let looksLikeMic = name.contains("microphone") || name.contains(" mic")

        switch device.transport {
        case .builtIn:
            if name.contains("macbook") { return 0 }
            if name.contains("built-in microphone") { return 1 }
            if name.contains("studio display") { return 2 }
            if looksLikeMic { return 3 }
            return 4
        case .usb:
            return looksLikeMic ? 5 : 6
        case .aggregate:
            return 7
        case .virtual, .continuity, .other, .bluetooth, .bluetoothLE:
            return Int.max
        }
    }
}
