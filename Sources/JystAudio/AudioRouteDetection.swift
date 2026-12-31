// CoreAudio device enumeration — thin wrapper around `AudioObjectGetPropertyData`
// for the properties `MicDeviceSelection` needs to apply SPEC §6.5.
//
// Pure read-only helpers: no listeners, no caching, no side effects. A fresh
// call reads the current system state. Threading is handled by the caller;
// CoreAudio's hardware-object reads are thread-safe.

import CoreAudio
import Foundation

public enum AudioRouteDetection {
    public enum Transport: String, Sendable, Equatable {
        case builtIn
        case bluetooth
        case bluetoothLE
        case usb
        case aggregate
        case virtual
        /// An iPhone used as a microphone (Continuity).
        case continuity
        case other
    }

    public struct Device: Sendable, Equatable {
        public let id: AudioDeviceID
        public let uid: String
        public let name: String
        public let transport: Transport
        public let inputChannelCount: UInt32

        public init(
            id: AudioDeviceID,
            uid: String,
            name: String,
            transport: Transport,
            inputChannelCount: UInt32
        ) {
            self.id = id
            self.uid = uid
            self.name = name
            self.transport = transport
            self.inputChannelCount = inputChannelCount
        }
    }

    public enum Error: Swift.Error, Equatable {
        case propertyReadFailed(OSStatus)
        case noDefaultDevice
    }

    // MARK: - Defaults

    public static func defaultInputDevice() throws -> AudioDeviceID {
        try readDefaultDevice(kAudioHardwarePropertyDefaultInputDevice)
    }

    public static func defaultOutputDevice() throws -> AudioDeviceID {
        try readDefaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
    }

    // MARK: - Enumeration

    /// All audio devices currently connected that report ≥1 input channel.
    /// An output-only device (a non-microphone BT headphone profile, a HDMI
    /// display, a plain USB speaker) is filtered out at read time so the
    /// picker never has to.
    public static func allInputDevices() throws -> [Device] {
        var size: UInt32 = 0
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let sizeStatus = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size)
        guard sizeStatus == noErr else { throw Error.propertyReadFailed(sizeStatus) }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        guard count > 0 else { return [] }

        var ids = [AudioDeviceID](repeating: 0, count: count)
        let status = ids.withUnsafeMutableBufferPointer { buf -> OSStatus in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, buf.baseAddress!)
        }
        guard status == noErr else { throw Error.propertyReadFailed(status) }

        var devices: [Device] = []
        for id in ids {
            let inputChannels = (try? readInputChannelCount(id)) ?? 0
            guard inputChannels > 0 else { continue }
            if let device = try? describe(id: id, inputChannelCount: inputChannels) {
                devices.append(device)
            }
        }
        return devices
    }

    /// Build a full `Device` from an `AudioDeviceID`. Callers that already
    /// know the input-channel count (e.g. `allInputDevices` enumeration)
    /// pass it in to save a property read; otherwise pass 0 and the picker
    /// treats this as "unknown, don't rank for inputs".
    public static func describe(id: AudioDeviceID, inputChannelCount: UInt32) throws -> Device {
        let uid = try readString(id, selector: kAudioDevicePropertyDeviceUID)
        let name = try readString(id, selector: kAudioDevicePropertyDeviceNameCFString)
        let transport = try readTransport(id)
        return Device(
            id: id,
            uid: uid,
            name: name,
            transport: transport,
            inputChannelCount: inputChannelCount
        )
    }

    // MARK: - Internals

    private static func readDefaultDevice(_ selector: AudioObjectPropertySelector) throws
        -> AudioDeviceID
    {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        guard status == noErr else { throw Error.propertyReadFailed(status) }
        guard deviceID != kAudioObjectUnknown else { throw Error.noDefaultDevice }
        return deviceID
    }

    private static func readInputChannelCount(_ id: AudioDeviceID) throws -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size)
        guard sizeStatus == noErr else { throw Error.propertyReadFailed(sizeStatus) }
        guard size > 0 else { return 0 }

        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: Int(size))
        defer { buffer.deallocate() }
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, buffer)
        guard status == noErr else { throw Error.propertyReadFailed(status) }

        let bufferList = buffer.withMemoryRebound(to: AudioBufferList.self, capacity: 1) {
            UnsafeMutableAudioBufferListPointer($0)
        }
        var channels: UInt32 = 0
        for buffer in bufferList {
            channels += buffer.mNumberChannels
        }
        return channels
    }

    private static func readString(_ id: AudioDeviceID, selector: AudioObjectPropertySelector)
        throws -> String
    {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        // Pass the CFString through `Unmanaged<CFString>?`: a direct
        // `&cfString` would be rejected under Swift 6 ("forming
        // UnsafeMutableRawPointer to a variable of type CFString; this is
        // likely incorrect"). `takeRetainedValue()` matches the +1 count
        // CoreAudio returns for the kAudioDeviceProperty*CFString selectors.
        var unmanaged: Unmanaged<CFString>?
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &unmanaged)
        guard status == noErr, let unmanaged else { throw Error.propertyReadFailed(status) }
        return unmanaged.takeRetainedValue() as String
    }

    private static func readTransport(_ id: AudioDeviceID) throws -> Transport {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transportValue: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(
            id, &address, 0, nil, &size, &transportValue)
        guard status == noErr else { throw Error.propertyReadFailed(status) }
        switch transportValue {
        case kAudioDeviceTransportTypeBuiltIn: return .builtIn
        case kAudioDeviceTransportTypeBluetooth: return .bluetooth
        case kAudioDeviceTransportTypeBluetoothLE: return .bluetoothLE
        case kAudioDeviceTransportTypeUSB: return .usb
        case kAudioDeviceTransportTypeAggregate: return .aggregate
        case kAudioDeviceTransportTypeVirtual: return .virtual
        case kAudioDeviceTransportTypeContinuityCaptureWired,
            kAudioDeviceTransportTypeContinuityCaptureWireless:
            return .continuity
        default: return .other
        }
    }
}
