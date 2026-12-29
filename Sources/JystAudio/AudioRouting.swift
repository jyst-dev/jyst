// Struct-of-closures wrapping the four `AudioRouteDetection` reads
// the coordinator makes. Pattern mirrors the vendored `MicInputHAL`
// (see `Packages/AudioTap/Sources/MicInputHAL.swift`): one real
// implementation that calls CoreAudio, plus a test implementation
// built from scripted answers.
//
// Only the routing READER is behind this seam. The `MicDeviceSelection`
// picker and `AudioRouteDetection.Device` values remain free-standing
// pure types — tests build `Device` literals directly.

import CoreAudio
import Foundation

public struct AudioRouting: Sendable {
    public var defaultInputDevice: @Sendable () throws -> AudioDeviceID
    public var defaultOutputDevice: @Sendable () throws -> AudioDeviceID
    public var allInputDevices: @Sendable () throws -> [AudioRouteDetection.Device]
    public var describe: @Sendable (AudioDeviceID, UInt32) throws -> AudioRouteDetection.Device

    public init(
        defaultInputDevice: @escaping @Sendable () throws -> AudioDeviceID,
        defaultOutputDevice: @escaping @Sendable () throws -> AudioDeviceID,
        allInputDevices: @escaping @Sendable () throws -> [AudioRouteDetection.Device],
        describe: @escaping @Sendable (AudioDeviceID, UInt32) throws -> AudioRouteDetection.Device
    ) {
        self.defaultInputDevice = defaultInputDevice
        self.defaultOutputDevice = defaultOutputDevice
        self.allInputDevices = allInputDevices
        self.describe = describe
    }

    /// Production routing — delegates to the real `AudioRouteDetection`.
    public static let system = AudioRouting(
        defaultInputDevice: AudioRouteDetection.defaultInputDevice,
        defaultOutputDevice: AudioRouteDetection.defaultOutputDevice,
        allInputDevices: AudioRouteDetection.allInputDevices,
        describe: AudioRouteDetection.describe(id:inputChannelCount:)
    )
}
