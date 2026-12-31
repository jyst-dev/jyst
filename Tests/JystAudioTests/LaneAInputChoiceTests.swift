import CoreAudio
import Foundation
import Testing

@testable import JystAudio

/// SPEC §6.5: which microphone Lane A uses, asked again during a recording.
@Suite("Lane A input choice")
struct LaneAInputChoiceTests {
    private static let macbook = device(1, "MacBook Pro Microphone", .builtIn)
    private static let speakers = device(2, "MacBook Pro Speakers", .builtIn)
    private static let airpods = device(3, "AirPods Pro", .bluetooth)
    private static let usb = device(4, "Yeti", .usb)

    /// The Mac's devices, which a test changes while the choice exists.
    private final class Mac: @unchecked Sendable {
        private let lock = NSLock()
        private var input: AudioRouteDetection.Device
        private var output: AudioRouteDetection.Device
        private var inputs: [AudioRouteDetection.Device]

        init(
            input: AudioRouteDetection.Device, output: AudioRouteDetection.Device,
            inputs: [AudioRouteDetection.Device]
        ) {
            (self.input, self.output, self.inputs) = (input, output, inputs)
        }

        func change(
            input: AudioRouteDetection.Device, output: AudioRouteDetection.Device,
            inputs: [AudioRouteDetection.Device]
        ) {
            lock.withLock { (self.input, self.output, self.inputs) = (input, output, inputs) }
        }

        var routing: AudioRouting {
            AudioRouting(
                defaultInputDevice: { self.lock.withLock { self.input.id } },
                defaultOutputDevice: { self.lock.withLock { self.output.id } },
                allInputDevices: { self.lock.withLock { self.inputs } },
                describe: { id, _ in
                    try self.lock.withLock {
                        guard
                            let found = ([self.input, self.output] + self.inputs)
                                .first(where: { $0.id == id })
                        else { throw AudioRouteDetection.Error.noDefaultDevice }
                        return found
                    }
                }
            )
        }
    }

    @Test("AirPods that connect during a recording are avoided")
    func airPodsConnectLater() {
        let mac = Mac(input: Self.macbook, output: Self.speakers, inputs: [Self.macbook])
        let choice = LaneAInputChoice(settingsUID: nil, routing: mac.routing)
        #expect(choice.automaticUID(current: nil, unusable: []) == Self.macbook.uid)

        // Between the two changes, and after both.
        for output in [Self.speakers, Self.airpods] {
            mac.change(
                input: Self.airpods, output: output, inputs: [Self.macbook, Self.airpods])
            #expect(
                choice.automaticUID(current: Self.macbook.uid, unusable: []) == Self.macbook.uid)
        }
    }

    @Test("AirPods are avoided at the start of a recording")
    func airPodsAtStart() {
        let mac = Mac(
            input: Self.airpods, output: Self.airpods, inputs: [Self.airpods, Self.macbook])
        let choice = LaneAInputChoice(settingsUID: nil, routing: mac.routing)
        #expect(choice.automaticUID(current: nil, unusable: []) == Self.macbook.uid)
    }

    @Test("A USB microphone is followed, and kept when AirPods connect")
    func usbMicrophone() {
        let inputs = [Self.macbook, Self.airpods, Self.usb]
        let mac = Mac(input: Self.usb, output: Self.airpods, inputs: inputs)
        let choice = LaneAInputChoice(settingsUID: nil, routing: mac.routing)
        #expect(choice.automaticUID(current: Self.macbook.uid, unusable: []) == Self.usb.uid)

        mac.change(input: Self.airpods, output: Self.airpods, inputs: inputs)
        #expect(choice.automaticUID(current: Self.usb.uid, unusable: []) == Self.usb.uid)

        mac.change(
            input: Self.airpods, output: Self.airpods, inputs: [Self.macbook, Self.airpods])
        #expect(choice.automaticUID(current: Self.usb.uid, unusable: []) == Self.macbook.uid)
    }

    @Test("AirPods are recorded when there is no other microphone, not Lane B's own device")
    func onlyAirPods() {
        let laneB = Self.device(9, "audiotap-123", .aggregate)
        let mac = Mac(input: Self.airpods, output: Self.airpods, inputs: [Self.airpods, laneB])
        let choice = LaneAInputChoice(settingsUID: nil, routing: mac.routing)
        #expect(choice.automaticUID(current: Self.airpods.uid, unusable: []) == Self.airpods.uid)
    }

    @Test("A microphone that cannot be used is replaced by the next one, AirPods last")
    func unusableMicrophones() {
        let inputs = [Self.airpods, Self.usb, Self.macbook]
        let mac = Mac(input: Self.airpods, output: Self.airpods, inputs: inputs)
        let choice = LaneAInputChoice(settingsUID: nil, routing: mac.routing)
        #expect(
            choice.automaticUID(current: Self.usb.uid, unusable: [Self.usb.uid])
                == Self.macbook.uid)
        #expect(
            choice.automaticUID(
                current: Self.usb.uid, unusable: [Self.usb.uid, Self.macbook.uid])
                == Self.airpods.uid)

        mac.change(input: Self.usb, output: Self.airpods, inputs: inputs)
        #expect(
            choice.automaticUID(current: Self.usb.uid, unusable: [Self.usb.uid])
                == Self.macbook.uid)
        #expect(
            choice.automaticUID(current: nil, unusable: Set(inputs.map(\.uid))) == nil)
    }

    @Test("AirPods that are not the default do not replace a default that failed")
    func failedDefault() {
        let mac = Mac(
            input: Self.macbook, output: Self.speakers, inputs: [Self.macbook, Self.airpods])
        let choice = LaneAInputChoice(settingsUID: nil, routing: mac.routing)
        #expect(choice.automaticUID(current: nil, unusable: [Self.macbook.uid]) == nil)
    }

    @Test("A virtual device is used only when it is the default")
    func virtualDevice() {
        let teams = Self.device(8, "Microsoft Teams Audio", .virtual)
        let mac = Mac(input: Self.airpods, output: Self.airpods, inputs: [Self.airpods, teams])
        let choice = LaneAInputChoice(settingsUID: nil, routing: mac.routing)
        #expect(choice.automaticUID(current: nil, unusable: []) == Self.airpods.uid)

        mac.change(input: teams, output: Self.airpods, inputs: [Self.airpods, teams])
        #expect(choice.automaticUID(current: nil, unusable: []) == teams.uid)
    }

    @Test("AirPods that connect do not replace a virtual microphone in use")
    func virtualMicrophoneInUse() {
        let krisp = Self.device(7, "Krisp Microphone", .virtual)
        for output in [Self.speakers, Self.airpods] {
            let mac = Mac(
                input: Self.airpods, output: output, inputs: [Self.macbook, Self.airpods, krisp])
            let choice = LaneAInputChoice(settingsUID: nil, routing: mac.routing)
            #expect(choice.automaticUID(current: krisp.uid, unusable: []) == krisp.uid)
        }
    }

    @Test("A new default that fails leaves the microphone in use")
    func newDefaultFails() {
        let interface = Self.device(6, "USB Interface", .usb)
        let mac = Mac(
            input: interface, output: Self.speakers, inputs: [Self.macbook, Self.usb, interface])
        let choice = LaneAInputChoice(settingsUID: nil, routing: mac.routing)
        #expect(
            choice.automaticUID(current: Self.usb.uid, unusable: [interface.uid])
                == Self.usb.uid)
    }

    @Test("A Thunderbolt microphone is used instead of AirPods")
    func thunderboltMicrophone() {
        let interface = Self.device(6, "Thunderbolt Interface", .other)
        let mac = Mac(
            input: Self.airpods, output: Self.airpods, inputs: [Self.airpods, interface])
        let choice = LaneAInputChoice(settingsUID: nil, routing: mac.routing)
        #expect(choice.automaticUID(current: nil, unusable: []) == interface.uid)
    }

    @Test("An iPhone that comes into range does not replace AirPods")
    func nearbyPhone() {
        let phone = Self.device(5, "iPhone Microphone", .continuity)
        let mac = Mac(input: Self.airpods, output: Self.airpods, inputs: [Self.airpods, phone])
        let choice = LaneAInputChoice(settingsUID: nil, routing: mac.routing)
        #expect(
            choice.automaticUID(current: Self.airpods.uid, unusable: []) == Self.airpods.uid)
    }

    @Test("Devices that cannot be read give no answer")
    func unreadableDevices() {
        let mac = Mac(input: Self.airpods, output: Self.airpods, inputs: [Self.airpods])
        var routing = mac.routing
        routing.allInputDevices = { throw AudioRouteDetection.Error.noDefaultDevice }
        let choice = LaneAInputChoice(settingsUID: nil, routing: routing)
        #expect(choice.automaticUID(current: Self.macbook.uid, unusable: []) == nil)
    }

    @Test("A microphone chosen in Settings counts only when it is connected")
    func chosenMicrophone() {
        let mac = Mac(
            input: Self.macbook, output: Self.speakers, inputs: [Self.macbook, Self.usb])
        #expect(
            LaneAInputChoice(settingsUID: Self.usb.uid, routing: mac.routing).chosenUID
                == Self.usb.uid)

        mac.change(input: Self.macbook, output: Self.speakers, inputs: [Self.macbook])
        #expect(
            LaneAInputChoice(settingsUID: Self.usb.uid, routing: mac.routing).chosenUID == nil)
        #expect(LaneAInputChoice(settingsUID: nil, routing: mac.routing).chosenUID == nil)
    }

    private static func device(
        _ id: AudioDeviceID, _ name: String, _ transport: AudioRouteDetection.Transport
    ) -> AudioRouteDetection.Device {
        AudioRouteDetection.Device(
            id: id, uid: "uid-\(id)", name: name, transport: transport,
            inputChannelCount: 1)
    }
}
