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
        #expect(choice.automaticUID() == nil)

        mac.change(
            input: Self.airpods, output: Self.airpods, inputs: [Self.macbook, Self.airpods])
        #expect(choice.automaticUID() == Self.macbook.uid)

        mac.change(input: Self.macbook, output: Self.speakers, inputs: [Self.macbook])
        #expect(choice.automaticUID() == nil)
    }

    @Test("A USB microphone is followed, also while AirPods play the sound")
    func usbMicrophone() {
        let mac = Mac(
            input: Self.usb, output: Self.airpods,
            inputs: [Self.macbook, Self.airpods, Self.usb])
        #expect(LaneAInputChoice(settingsUID: nil, routing: mac.routing).automaticUID() == nil)
    }

    @Test("AirPods are recorded when there is no other microphone")
    func onlyAirPods() {
        let mac = Mac(input: Self.airpods, output: Self.airpods, inputs: [Self.airpods])
        #expect(LaneAInputChoice(settingsUID: nil, routing: mac.routing).automaticUID() == nil)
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
