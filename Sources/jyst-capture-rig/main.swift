// Capture test rig (SPEC §16, issue #64). Run it with scripts/capture-rig.sh,
// which signs it and opens it as an app; started any other way, macOS checks
// the terminal's permissions instead of the rig's and Lane B records silence.
//
//   play [device uid]                          one marker player
//   restore <work dir>                         put default audio devices back
//   run <work dir> <fake call app> [scenario ...]

import AVFoundation
import CaptureRigCore
import Foundation

private struct Report: Codable {
    var error: String?
    var results: [ScenarioRunner.Result] = []
}

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("capture rig: \(message)\n".utf8))
    exit(2)
}

@MainActor
private func runScenarios(
    workDirectory: URL, fakeCallApp: URL, names: [String], backup: DeviceBackup
) async -> Report {
    let unknown = names.filter { name in !Scenario.all.contains { $0.name == name } }
    guard unknown.isEmpty else {
        return Report(error: "unknown scenario: \(unknown.joined(separator: ", "))")
    }
    guard await AVCaptureDevice.requestAccess(for: .audio) else {
        return Report(error: "Microphone is not allowed for CaptureRig in System Settings")
    }
    let runner = ScenarioRunner(
        fakeCallApp: fakeCallApp, workDirectory: workDirectory, backup: backup)
    var report = Report()
    do {
        for scenario in Scenario.all where names.isEmpty || names.contains(scenario.name) {
            report.results.append(try await runner.run(scenario))
        }
    } catch {
        report.error = "\(error)"
    }
    return report
}

private let arguments = Array(CommandLine.arguments.dropFirst())
// A player that exits early must not take the runner down with it.
signal(SIGPIPE, SIG_IGN)

switch arguments.first {
case "play":
    do {
        try MarkerPlayer.run(deviceUID: arguments.dropFirst().first)
    } catch {
        fail("\(error)")
    }

case "restore" where arguments.count == 2:
    do {
        let directory = URL(fileURLWithPath: arguments[1])
        try DeviceBackup(url: directory.appendingPathComponent("devices.json")).restore()
    } catch {
        fail("could not restore the default audio devices: \(error)")
    }

case "run" where arguments.count >= 3:
    let workDirectory = URL(fileURLWithPath: arguments[1])
    let backup = DeviceBackup(url: workDirectory.appendingPathComponent("devices.json"))
    Task { @MainActor in
        let report = await runScenarios(
            workDirectory: workDirectory, fakeCallApp: URL(fileURLWithPath: arguments[2]),
            names: Array(arguments.dropFirst(3)), backup: backup)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(
                to: workDirectory.appendingPathComponent("report.json"), options: .atomic)
        } catch {
            fail("could not write the report: \(error)")
        }
        exit(0)
    }
    RunLoop.main.run()

default:
    fail("use scripts/capture-rig.sh")
}
