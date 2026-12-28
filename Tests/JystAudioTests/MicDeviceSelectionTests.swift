import CoreAudio
import Foundation
import Testing

@testable import JystAudio

@Suite("MicDeviceSelection — SPEC §6.5 picker")
struct MicDeviceSelectionTests {
    // MARK: - Fixtures

    private let macbookMic = AudioRouteDetection.Device(
        id: 10, uid: "BuiltInMicrophoneDevice",
        name: "MacBook Pro Microphone",
        transport: .builtIn, inputChannelCount: 1
    )
    private let studioDisplayMic = AudioRouteDetection.Device(
        id: 11, uid: "AppleDisplayCMUI:StudioDisplay",
        name: "Studio Display Microphone",
        transport: .builtIn, inputChannelCount: 1
    )
    private let usbYeti = AudioRouteDetection.Device(
        id: 20, uid: "BlueYeti-00000",
        name: "Blue Yeti",
        transport: .usb, inputChannelCount: 2
    )
    private let airpodsInput = AudioRouteDetection.Device(
        id: 30, uid: "AirPodsPro-ABCD-input",
        name: "Mac's AirPods",
        transport: .bluetooth, inputChannelCount: 1
    )
    private let airpodsOutput = AudioRouteDetection.Device(
        id: 31, uid: "AirPodsPro-ABCD-input",  // SAME UID as input — HFP trigger
        name: "Mac's AirPods",
        transport: .bluetooth, inputChannelCount: 0
    )
    private let builtInSpeakers = AudioRouteDetection.Device(
        id: 40, uid: "BuiltInSpeakerDevice",
        name: "MacBook Pro Speakers",
        transport: .builtIn, inputChannelCount: 0
    )
    private let unknownTransportHeadset = AudioRouteDetection.Device(
        id: 50, uid: "GenericBTDongle-9999",
        name: "Generic Bluetooth Headset",
        transport: .other, inputChannelCount: 1
    )
    private let usbAdapterNotHeadset = AudioRouteDetection.Device(
        id: 60, uid: "USBAdapter-1234",
        name: "Bluetooth USB Dongle",  // name mentions BT, transport says USB
        transport: .usb, inputChannelCount: 2
    )

    // MARK: - Default-is-safe

    @Test("Built-in mic + built-in speakers → .defaultIsSafe")
    func builtInMicAndBuiltInSpeakers() {
        let selection = MicDeviceSelection.select(
            defaultInput: macbookMic,
            defaultOutput: builtInSpeakers,
            availableInputs: [macbookMic]
        )
        #expect(selection.reason == .defaultIsSafe)
        #expect(selection.selectedInput.id == macbookMic.id)
        #expect(!selection.didOverrideDefault)
    }

    @Test("USB mic + AirPods output → USB kept (Yeti scenario)")
    func usbMicWithBluetoothOutput() {
        let selection = MicDeviceSelection.select(
            defaultInput: usbYeti,
            defaultOutput: airpodsOutput,
            availableInputs: [usbYeti, macbookMic]
        )
        #expect(selection.reason == .defaultIsSafe)
        #expect(selection.selectedInput.id == usbYeti.id)
    }

    @Test("Built-in mic + AirPods output (output-only BT) → .defaultIsSafe")
    func builtInMicWithBluetoothOutput() {
        let selection = MicDeviceSelection.select(
            defaultInput: macbookMic,
            defaultOutput: airpodsOutput,
            availableInputs: [macbookMic]
        )
        #expect(selection.reason == .defaultIsSafe)
    }

    // MARK: - BT swap (the fix)

    @Test("AirPods input + AirPods output (same UID) → switched to built-in")
    func airpodsSameUIDSwappedToBuiltIn() {
        let selection = MicDeviceSelection.select(
            defaultInput: airpodsInput,
            defaultOutput: airpodsOutput,
            availableInputs: [airpodsInput, macbookMic]
        )
        #expect(selection.reason == .preferredBuiltInForBluetoothHeadset)
        #expect(selection.selectedInput.id == macbookMic.id)
        #expect(selection.didOverrideDefault)
    }

    @Test("AirPods input + no output info → swap (secondary heuristic)")
    func airpodsInputNoOutputInfo() {
        let selection = MicDeviceSelection.select(
            defaultInput: airpodsInput,
            defaultOutput: nil,
            availableInputs: [airpodsInput, macbookMic]
        )
        #expect(selection.reason == .preferredBuiltInForBluetoothHeadset)
        #expect(selection.selectedInput.id == macbookMic.id)
    }

    @Test("AirPods input + different BT output → still swap (both BT)")
    func airpodsInputDifferentBTOutput() {
        let differentBT = AudioRouteDetection.Device(
            id: 32, uid: "OtherBT-XYZ", name: "Beats Studio",
            transport: .bluetooth, inputChannelCount: 0
        )
        let selection = MicDeviceSelection.select(
            defaultInput: airpodsInput,
            defaultOutput: differentBT,
            availableInputs: [airpodsInput, macbookMic]
        )
        #expect(selection.reason == .preferredBuiltInForBluetoothHeadset)
        #expect(selection.selectedInput.id == macbookMic.id)
    }

    // MARK: - Ranking

    @Test("Built-in MacBook mic beats Studio Display mic")
    func macbookMicBeatsStudioDisplay() {
        let selection = MicDeviceSelection.select(
            defaultInput: airpodsInput,
            defaultOutput: airpodsOutput,
            availableInputs: [airpodsInput, studioDisplayMic, macbookMic]
        )
        #expect(selection.selectedInput.id == macbookMic.id)
    }

    @Test("Built-in mic beats USB mic")
    func builtInBeatsUSB() {
        let selection = MicDeviceSelection.select(
            defaultInput: airpodsInput,
            defaultOutput: airpodsOutput,
            availableInputs: [airpodsInput, usbYeti, macbookMic]
        )
        #expect(selection.selectedInput.id == macbookMic.id)
    }

    @Test("USB mic chosen when no built-in available")
    func usbPickedWithoutBuiltIn() {
        let selection = MicDeviceSelection.select(
            defaultInput: airpodsInput,
            defaultOutput: airpodsOutput,
            availableInputs: [airpodsInput, usbYeti]
        )
        #expect(selection.reason == .preferredBuiltInForBluetoothHeadset)
        #expect(selection.selectedInput.id == usbYeti.id)
    }

    // MARK: - Headless Mac (the SPEC §6.5 fallback)

    @Test("Only AirPods available → .noBuiltInFallbackAvailable, record anyway")
    func headlessMacRecordsAnyway() {
        let selection = MicDeviceSelection.select(
            defaultInput: airpodsInput,
            defaultOutput: airpodsOutput,
            availableInputs: [airpodsInput]
        )
        #expect(selection.reason == .noBuiltInFallbackAvailable)
        #expect(selection.selectedInput.id == airpodsInput.id)
        #expect(!selection.didOverrideDefault)
    }

    // MARK: - Transport-unknown devices

    @Test("Unknown-transport device with BT-sounding name → treated as BT")
    func unknownTransportBTByName() {
        #expect(MicDeviceSelection.isBluetoothHeadset(unknownTransportHeadset))
    }

    @Test("USB adapter named 'Bluetooth' → NOT treated as BT (trust transport)")
    func usbAdapterNotBT() {
        #expect(!MicDeviceSelection.isBluetoothHeadset(usbAdapterNotHeadset))
    }
}
