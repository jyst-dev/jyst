import CaptureRigCore
import Foundation
import JystAudio

/// Records one scenario with the recorders the app ships.
///
/// Runs on the main actor because `RecordingCoordinator` starts the recorders
/// there too, and `AppAudioCapture` handles its restarts on the main queue.
@MainActor
struct ScenarioRunner {
    let fakeCallApp: URL
    let workDirectory: URL
    let backup: DeviceBackup

    struct Result: Codable {
        let scenario: String
        let summary: String
        let skipped: String?
        let checks: [Evaluation.Check]
        var passed: Bool { skipped == nil && checks.allSatisfy(\.passed) }
    }

    func run(_ scenario: Scenario) async throws -> Result {
        var change: (role: AudioDevices.Role, uid: String, at: Double)?
        if let planned = scenario.change {
            let role: AudioDevices.Role = planned.kind == .microphone ? .microphone : .output
            guard
                let other = try AudioDevices.alternative(to: AudioDevices.current(role), role: role)
            else {
                return Result(
                    scenario: scenario.name, summary: scenario.summary,
                    skipped: "needs a second wired \(role.rawValue)", checks: [])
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
            CommandLine.arguments[0], deviceUID: AudioDevices.current(.output).uid)
        defer { local.stop() }
        var participants: [Int: Player] = [:]
        defer { for player in participants.values { player.stop() } }
        for (index, participant) in scenario.participants.enumerated()
        where participant.launchesAt == nil {
            participants[index] = try Player.launch(helperPath)
        }

        let target = CallTargetDetector.Target(
            processIdentifier: participants.values.first?.pid ?? 0,
            bundleIdentifier: "dev.jyst.FakeCall", bundleURL: fakeCallApp)
        let laneAURL = directory.appendingPathComponent("laneA.pcm")
        let laneBURL = directory.appendingPathComponent("laneB.pcm")
        let microphone = MicRecorder(outputURL: laneAURL)
        let system = SystemAudioRecorder(target: target, outputURL: laneBURL)

        // Same order as `RecordingCoordinator.runStartFlow`.
        let recordingStart = HostClock.now()
        try microphone.start()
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
                let player = try Player.launch(helperPath)
                participants[index] = player
                cue(player, participant.events)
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
        return Result(
            scenario: scenario.name, summary: scenario.summary, skipped: nil,
            checks: evaluation.checks)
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

    /// Returns once the process has its audio output open.
    static func launch(_ path: String, deviceUID: String? = nil) throws -> Player {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["play"] + (deviceUID.map { [$0] } ?? [])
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

    func stop() {
        try? input.close()
        process.waitUntilExit()
    }
}
