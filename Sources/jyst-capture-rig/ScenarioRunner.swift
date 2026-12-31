import CaptureRigCore
import CoreAudio
import Foundation
import JystAudio

/// Records one scenario with the recorders the app ships.
///
/// Runs on the main actor because `RecordingCoordinator` starts the recorders
/// there too, and `AppAudioCapture` handles its restarts on the main queue.
@MainActor
struct ScenarioRunner {
    /// Nearly inaudible. The tap copies the sound before it reaches a speaker,
    /// so Lane B does not need it loud, and an output the rig switches to may
    /// have its volume all the way up.
    private static let callLevel: Float = 0.02
    /// The microphone has to hear this one.
    private static let roomLevel: Float = 0.4

    let fakeCallApp: URL
    let workDirectory: URL
    let backup: DeviceBackup

    enum Outcome {
        case checked([Evaluation.Check])
        case skipped(String)
    }

    func run(_ scenario: Scenario) async throws -> Outcome {
        var change: (role: AudioDevices.Role, uid: String, at: Double)?
        if let planned = scenario.change {
            let role: AudioDevices.Role = planned.kind == .microphone ? .microphone : .output
            guard
                let other = try AudioDevices.alternative(to: AudioDevices.current(role), role: role)
            else {
                return .skipped("needs a second wired \(role.rawValue)")
            }
            change = (role, other.uid, planned.at)
        }

        let directory =
            workDirectory
            .appendingPathComponent("recordings", isDirectory: true)
            .appendingPathComponent(scenario.name, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        // Pinned, so the microphone keeps hearing it when the output changes.
        let local = try Player.launch(
            CommandLine.arguments[0], level: Self.roomLevel,
            deviceUID: AudioDevices.current(.output).uid)
        defer { local.stop() }
        var participants: [Int: Player] = [:]
        defer { for player in participants.values { player.stop() } }
        for (index, participant) in scenario.participants.enumerated()
        where participant.launchesAt == nil {
            participants[index] = try Player.launch(
                helperPath, level: Self.callLevel, opensLater: participant.opensOutputAt != nil)
        }

        let target = CallTargetDetector.Target(
            processIdentifier: participants.values.first?.pid ?? 0,
            bundleIdentifier: "dev.jyst.FakeCall", bundleURL: fakeCallApp)
        let laneAURL = directory.appendingPathComponent("laneA.pcm")
        let laneBURL = directory.appendingPathComponent("laneB.pcm")
        let microphone = MicRecorder(
            outputURL: laneAURL,
            automaticInputDeviceUID: LaneAInputChoice(settingsUID: nil).automaticUID(
                current:unusable:))
        let system = SystemAudioRecorder(target: target, outputURL: laneBURL)

        // Same order as `RecordingCoordinator.runStartFlow`.
        let recordingStart = HostClock.now()
        try microphone.start()
        system.recordingStart = AudioGetCurrentHostTime()
        do {
            try system.start()
        } catch {
            _ = try? microphone.stop()
            throw error
        }
        let eventsStart = HostClock.now()

        func cue(_ player: Player, _ events: [Scenario.Event]) {
            for event in events { player.play(event.marker, at: eventsStart + event.at) }
        }
        cue(local, scenario.localEvents)
        for (index, player) in participants { cue(player, scenario.participants[index].events) }

        do {
            for (index, participant) in scenario.participants.enumerated() {
                guard let launchesAt = participant.launchesAt else { continue }
                try await sleep(until: eventsStart + launchesAt)
                let player = try Player.launch(helperPath, level: Self.callLevel)
                participants[index] = player
                cue(player, participant.events)
            }
            for (index, participant) in scenario.participants.enumerated() {
                guard let opensOutputAt = participant.opensOutputAt else { continue }
                try await sleep(until: eventsStart + opensOutputAt)
                participants[index]?.openOutput()
            }
            if let change {
                try await sleep(until: eventsStart + change.at)
                try backup.save()
                try AudioDevices.setCurrent(change.role, uid: change.uid)
            }
            try await sleep(until: eventsStart + scenario.duration)
        } catch {
            system.stop()
            _ = try? microphone.stop()
            try? backup.restore()
            throw error
        }

        // Same order as `RecordingCoordinator.runStopFlow`.
        let stop = HostClock.now()
        system.stop()
        _ = try microphone.stop()
        try backup.restore()

        let evaluation = Evaluation(
            scenario: scenario,
            laneA: try Self.loadInt16(laneAURL), laneB: try Self.loadFloat32(laneBURL),
            eventsStart: eventsStart - recordingStart, stop: stop - recordingStart)
        return .checked(evaluation.checks)
    }

    private var helperPath: String {
        fakeCallApp.appendingPathComponent("Contents/Helpers/FakeCallAudio").path
    }

    private func sleep(until hostSeconds: Double) async throws {
        try await Task.sleep(for: .seconds(max(0, hostSeconds - HostClock.now())))
    }

    private static func loadInt16(_ url: URL) throws -> [Float] {
        try Data(contentsOf: url).withUnsafeBytes { bytes in
            bytes.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32_768 }
        }
    }

    private static func loadFloat32(_ url: URL) throws -> [Float] {
        try Data(contentsOf: url).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}

/// A `MarkerPlayer` running in its own process.
@MainActor
final class Player {
    private let process: Process
    private let input: FileHandle

    var pid: pid_t { process.processIdentifier }

    /// Returns once the process has its audio output open, or with `opensLater`
    /// ready to open.
    static func launch(
        _ path: String, level: Float, deviceUID: String? = nil, opensLater: Bool = false
    ) throws -> Player {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments =
            [opensLater ? "play-later" : "play", "\(level)"] + (deviceUID.map { [$0] } ?? [])
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        guard output.fileHandleForReading.availableData.starts(with: Data("ready".utf8)) else {
            process.terminate()
            throw RigError("a marker player did not start")
        }
        return Player(process: process, input: input.fileHandleForWriting)
    }

    private init(process: Process, input: FileHandle) {
        self.process = process
        self.input = input
    }

    func play(_ marker: Marker, at hostSeconds: Double) {
        try? input.write(contentsOf: Data("\(marker.id) \(hostSeconds)\n".utf8))
    }

    func openOutput() {
        try? input.write(contentsOf: Data("open\n".utf8))
    }

    func stop() {
        try? input.close()
        process.waitUntilExit()
    }
}
