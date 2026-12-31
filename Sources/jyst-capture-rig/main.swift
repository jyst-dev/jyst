// Capture test rig (SPEC §16, issue #64). Run it with scripts/capture-rig.sh,
// which signs it and opens it as an app; started any other way, macOS checks
// the terminal's permissions instead of the rig's and Lane B records silence.
//
//   play <level> [device uid]                  one marker player
//   play-later <level>                         one that opens its output when told
//   restore <work dir>                         put default audio devices back
//   run <work dir> <fake call app> [scenario ...]

import AVFoundation
import CaptureRigCore
import Foundation

/// Text for scripts/capture-rig.sh to print. The last line is the verdict,
/// because `open` does not pass on the rig's exit status.
private struct Report {
    private var lines: [String] = []
    private var passed = true

    var text: String {
        (lines + ["", passed ? "PASSED" : "FAILED", ""]).joined(separator: "\n")
    }

    mutating func add(_ scenario: Scenario, _ outcome: ScenarioRunner.Outcome) {
        lines += ["", "\(scenario.name): \(scenario.summary)"]
        switch outcome {
        case .skipped(let reason):
            lines.append("  SKIP  \(reason)")
        case .checked(let checks):
            for check in checks {
                lines.append("  \(check.passed ? "ok  " : "FAIL")  \(check.name): \(check.detail)")
                passed = passed && check.passed
            }
        }
    }

    mutating func stop(_ problem: String) {
        lines += ["", "Stopped: \(problem)"]
        passed = false
    }
}

private func fail(_ message: String) -> Never {
    warn(message)
    exit(2)
}

@MainActor
private func runScenarios(
    workDirectory: URL, fakeCallApp: URL, names: [String], backup: DeviceBackup
) async -> Report {
    var report = Report()
    let unknown = names.filter { name in !Scenario.all.contains { $0.name == name } }
    guard unknown.isEmpty else {
        report.stop("unknown scenario: \(unknown.joined(separator: ", "))")
        return report
    }
    guard await AVCaptureDevice.requestAccess(for: .audio) else {
        report.stop("Microphone is not allowed for CaptureRig in System Settings")
        return report
    }
    let runner = ScenarioRunner(
        fakeCallApp: fakeCallApp, workDirectory: workDirectory, backup: backup)
    do {
        for scenario in Scenario.all where names.isEmpty || names.contains(scenario.name) {
            report.add(scenario, try await runner.run(scenario))
        }
    } catch {
        report.stop("\(error)")
    }
    return report
}

private let arguments = Array(CommandLine.arguments.dropFirst())
// A player that exits early must not take the runner down with it.
signal(SIGPIPE, SIG_IGN)

switch arguments.first {
case "play" where arguments.count >= 2:
    do {
        guard let level = Float(arguments[1]) else { throw RigError("bad level") }
        try MarkerPlayer.run(level: level, deviceUID: arguments.dropFirst(2).first)
    } catch {
        fail("\(error)")
    }

case "play-later" where arguments.count == 2:
    do {
        guard let level = Float(arguments[1]) else { throw RigError("bad level") }
        try MarkerPlayer.run(level: level, deviceUID: nil, opensLater: true)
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
    do {
        // Lets the script stop the rig, which `open` started and Ctrl-C misses.
        try Data("\(getpid())\n".utf8).write(to: workDirectory.appendingPathComponent("rig.pid"))
    } catch {
        fail("could not write the pid file: \(error)")
    }
    Task { @MainActor in
        let report = await runScenarios(
            workDirectory: workDirectory, fakeCallApp: URL(fileURLWithPath: arguments[2]),
            names: Array(arguments.dropFirst(3)), backup: backup)
        do {
            try Data(report.text.utf8).write(
                to: workDirectory.appendingPathComponent("report.txt"), options: .atomic)
        } catch {
            fail("could not write the report: \(error)")
        }
        exit(0)
    }
    RunLoop.main.run()

default:
    fail("use scripts/capture-rig.sh")
}
