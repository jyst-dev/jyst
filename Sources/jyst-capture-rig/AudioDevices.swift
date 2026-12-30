import CoreAudio
import Foundation
import JystAudio

struct RigError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func warn(_ message: String) {
    FileHandle.standardError.write(Data("capture rig: \(message)\n".utf8))
}

func check(_ status: OSStatus, _ action: String) throws {
    guard status == noErr else { throw RigError("could not \(action) (OSStatus \(status))") }
}

/// Reads and changes the Mac's default audio devices.
enum AudioDevices {
    enum Role: String, Codable, CaseIterable {
        case microphone
        case output

        fileprivate var selector: AudioObjectPropertySelector {
            switch self {
            case .microphone: kAudioHardwarePropertyDefaultInputDevice
            case .output: kAudioHardwarePropertyDefaultOutputDevice
            }
        }

        fileprivate var scope: AudioObjectPropertyScope {
            switch self {
            case .microphone: kAudioDevicePropertyScopeInput
            case .output: kAudioDevicePropertyScopeOutput
            }
        }
    }

    static func current(_ role: Role) throws -> AudioRouteDetection.Device {
        let id =
            switch role {
            case .microphone: try AudioRouteDetection.defaultInputDevice()
            case .output: try AudioRouteDetection.defaultOutputDevice()
            }
        return try AudioRouteDetection.describe(id: id, inputChannelCount: 0)
    }

    static func setCurrent(_ role: Role, uid: String) throws {
        var id = try id(forUID: uid)
        var address = globalAddress(role.selector)
        try check(
            AudioObjectSetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                UInt32(MemoryLayout<AudioDeviceID>.size), &id),
            "change the default \(role.rawValue)")
    }

    /// Another wired device to switch to, or nil when the Mac has only one.
    /// Bluetooth is left out because opening its microphone changes the
    /// headset's audio mode, and virtual devices because they are other apps'.
    static func alternative(to current: AudioRouteDetection.Device, role: Role) throws
        -> AudioRouteDetection.Device?
    {
        try allIDs()
            .filter { hasStreams($0, scope: role.scope) }
            .compactMap { try? AudioRouteDetection.describe(id: $0, inputChannelCount: 0) }
            .filter { $0.uid != current.uid }
            .first { isWired($0.id) }
    }

    static func isConnected(uid: String) throws -> Bool {
        try allIDs().contains {
            (try? AudioRouteDetection.describe(id: $0, inputChannelCount: 0))?.uid == uid
        }
    }

    static func id(forUID uid: String) throws -> AudioDeviceID {
        for id in try allIDs() {
            let device = try? AudioRouteDetection.describe(id: id, inputChannelCount: 0)
            if device?.uid == uid { return id }
        }
        throw RigError("audio device \(uid) is not connected")
    }

    private static func allIDs() throws -> [AudioDeviceID] {
        var address = globalAddress(kAudioHardwarePropertyDevices)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        try check(
            AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size), "list audio devices")
        var ids = [AudioDeviceID](
            repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        try check(
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids),
            "list audio devices")
        return ids
    }

    private static func hasStreams(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams, mScope: scope,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }

    /// Reads the transport itself: `AudioRouteDetection` reports HDMI and
    /// DisplayPort as `.other`, but also an iPhone microphone and AirPlay.
    private static func isWired(_ id: AudioDeviceID) -> Bool {
        var address = globalAddress(kAudioDevicePropertyTransportType)
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let wired = [
            kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeUSB,
            kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort,
            kAudioDeviceTransportTypeThunderbolt,
        ]
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &transport) == noErr
            && wired.contains(transport)
    }

    private static func globalAddress(_ selector: AudioObjectPropertySelector)
        -> AudioObjectPropertyAddress
    {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
    }
}

/// Remembers the user's default devices on disk while a scenario changes one,
/// so they can be put back even if the runner is killed.
struct DeviceBackup {
    let url: URL

    func save() throws {
        var uids: [String: String] = [:]
        for role in AudioDevices.Role.allCases {
            uids[role.rawValue] = try AudioDevices.current(role).uid
        }
        try JSONEncoder().encode(uids).write(to: url, options: .atomic)
    }

    /// Does nothing when no backup is pending. A device that was unplugged in
    /// the meantime is left for macOS to replace, so it cannot block later
    /// runs. The backup is kept if changing a device fails.
    func restore() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var failure: (any Error)?
        let uids = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
        for role in AudioDevices.Role.allCases {
            guard let uid = uids[role.rawValue] else { continue }
            do {
                guard try AudioDevices.isConnected(uid: uid) else {
                    warn("the original \(role.rawValue) is no longer connected")
                    continue
                }
                if (try? AudioDevices.current(role))?.uid != uid {
                    try AudioDevices.setCurrent(role, uid: uid)
                }
            } catch {
                failure = error
            }
        }
        if let failure { throw failure }
        try FileManager.default.removeItem(at: url)
    }
}
