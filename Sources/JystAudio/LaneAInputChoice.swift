import Foundation
import os.log

private let inputLogger = Logger(
    subsystem: "dev.jyst.Jyst",
    category: "LaneAInputChoice"
)

/// Which microphone Lane A records from (SPEC §6.5).
///
/// One value lasts one recording. `chosenUID` is the microphone picked in
/// Settings, read once at the start because a new choice applies from the
/// next recording (SPEC §10.9). `automaticUID` is asked again whenever the
/// input, the output or the list of devices changes, so AirPods that connect
/// during a recording are avoided the same way as at its start.
public struct LaneAInputChoice: Sendable {
    /// The microphone picked in Settings, when it is connected.
    public let chosenUID: String?
    private let routing: AudioRouting

    public init(settingsUID: String?, routing: AudioRouting = .system) {
        self.routing = routing
        let inputs = settingsUID == nil ? [] : (try? routing.allInputDevices()) ?? []
        chosenUID = settingsUID.flatMap { uid in
            inputs.contains { $0.uid == uid } ? uid : nil
        }
        if let chosenUID {
            inputLogger.info(
                "Lane A: honouring Settings-chosen mic (uid=\(chosenUID, privacy: .public))"
            )
        }
    }

    /// The microphone to use while the chosen one is not in use, given the one
    /// recorded from so far and those that cannot be used. Nil when the devices
    /// cannot be read or none is left. Reads Core Audio, so not for the main
    /// thread while a recording runs.
    public func automaticUID(current: String?, unusable: Set<String>) -> String? {
        let defaultInput: AudioRouteDetection.Device
        let inputs: [AudioRouteDetection.Device]
        do {
            defaultInput = try routing.describe(try routing.defaultInputDevice(), 1)
            // Lane B records through an aggregate device of Jyst's own, which
            // is listed here like a microphone.
            inputs = try routing.allInputDevices().filter {
                !Self.isLaneBDevice($0) && !unusable.contains($0.uid)
            }
        } catch {
            inputLogger.warning(
                "SPEC §6.5 picker skipped (route read failed): \(String(describing: error), privacy: .public)"
            )
            return nil
        }
        // SPEC §6.5's fallbacks. Not the virtual devices call apps install,
        // which are silent unless those run, nor an iPhone that is nearby.
        let fallbacks = inputs.filter {
            !MicDeviceSelection.isBluetoothHeadset($0)
                && [.builtIn, .usb, .aggregate].contains($0.transport)
        }
        let defaultIsUsable = inputs.contains { $0.uid == defaultInput.uid }

        // A headset that connects, or stays the default after the sound moved
        // away from it, does not replace a microphone that works. Nor does a
        // default input that failed.
        if !defaultIsUsable || MicDeviceSelection.isBluetoothHeadset(defaultInput),
            let inUse = inputs.first(where: { $0.uid == current }),
            !MicDeviceSelection.isBluetoothHeadset(inUse)
        {
            return inUse.uid
        }

        guard defaultIsUsable else {
            // Never a headset that is not even the default: with nothing else
            // left, the default gets another try.
            return fallbacks.min {
                MicDeviceSelection.rank(for: $0) < MicDeviceSelection.rank(for: $1)
            }?.uid
        }

        let selection = MicDeviceSelection.select(
            defaultInput: defaultInput,
            defaultOutput: (try? routing.defaultOutputDevice()).flatMap {
                try? routing.describe($0, 0)
            },
            availableInputs: fallbacks
        )
        switch selection.reason {
        case .preferredBuiltInForBluetoothHeadset:
            inputLogger.info(
                "Lane A: avoiding BT headset input; recording from \(selection.selectedInput.name, privacy: .public) (uid=\(selection.selectedInput.uid, privacy: .public))"
            )
        case .noBuiltInFallbackAvailable:
            inputLogger.error(
                "Lane A: BT headset is the only input (headless Mac?) — recording from \(selection.selectedInput.name, privacy: .public); audio will be HFP quality"
            )
        case .defaultIsSafe:
            break
        }
        return selection.selectedInput.uid
    }

    /// `AudioTap` names its devices `audiotap-…`.
    private static func isLaneBDevice(_ device: AudioRouteDetection.Device) -> Bool {
        device.transport == .aggregate && device.name.hasPrefix("audiotap-")
    }
}
