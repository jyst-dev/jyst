// The Getting Started window shown on first run. Hosted inside an
// NSWindow by `AppDelegate` so the window lifecycle (center on
// screen, bring to front, close cleanly on Done) is predictable on
// macOS 14 — SwiftUI's `Window` scene auto-open behavior is not a
// first-class API there. The view itself is pure SwiftUI and binds
// to `OnboardingCoordinator` via `@Environment`.

import AppKit
import JystTranscription
import SwiftUI

struct OnboardingWindow: View {
    @Environment(OnboardingCoordinator.self) private var coordinator
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            hero
                .padding(.bottom, 18)
            rowsCard
            Text("Please ensure you have permission from all participants before recording.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .padding(.top, 10)
                .padding(.horizontal, 4)
            Spacer(minLength: 12)
            doneRow
                .padding(.top, 12)
        }
        .padding(22)
        .frame(width: 480)
        .onAppear { coordinator.refresh() }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                JystMark()
                Text("Welcome to Jyst")
                    .font(.system(size: 19, weight: .semibold))
            }
            Text("Four quick things, then you’re set to record.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
    }

    private var rowsCard: some View {
        VStack(spacing: 0) {
            MicrophoneRow()
            rowDivider
            SystemAudioRow()
            rowDivider
            SpeechModelRow()
            rowDivider
            SaveNotesInRow()
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var rowDivider: some View {
        Divider().opacity(0.6)
    }

    private var doneRow: some View {
        HStack {
            Text(doneHint)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            Button("Done") {
                coordinator.tapFinish()
                onDone()
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .disabled(!coordinator.canFinish)
            .keyboardShortcut(.defaultAction)
        }
    }

    private var doneHint: String {
        if coordinator.canFinish { return "You’re all set." }
        return "Allow both and download the model to continue."
    }
}

// MARK: - Jyst mark

/// Two-bar Jyst mark: apricot `You`, aqua `Others`, per SPEC §2.
private struct JystMark: View {
    var body: some View {
        VStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2.5)
                .fill(Color(red: 232 / 255, green: 160 / 255, blue: 138 / 255))
                .frame(width: 30, height: 7)
            RoundedRectangle(cornerRadius: 2.5)
                .fill(Color(red: 112 / 255, green: 199 / 255, blue: 199 / 255))
                .frame(width: 30, height: 7)
        }
        .frame(width: 30, height: 26)
    }
}

// MARK: - Rows

private struct MicrophoneRow: View {
    @Environment(OnboardingCoordinator.self) private var coordinator

    var body: some View {
        RowFrame(
            icon: "mic",
            title: "Microphone",
            help: "Lets Jyst hear your side of the call. Audio stays on this Mac."
        ) {
            switch coordinator.microphone {
            case .allowed:
                allowedCheckmark
            case .denied:
                notAllowedActions { coordinator.tapMicrophoneAction() }
            case .needed:
                Button("Allow") { coordinator.tapMicrophoneAction() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .frame(minWidth: 80)
            case .inProgress:
                ProgressView().controlSize(.small).frame(minWidth: 80)
            case .notCheckedYet, .downloadingModel, .downloadPaused:
                EmptyView()
            }
        }
    }
}

private struct SystemAudioRow: View {
    @Environment(OnboardingCoordinator.self) private var coordinator

    var body: some View {
        RowFrame(
            icon: "speaker.wave.2",
            title: "System Audio Recording",
            help:
                "Lets Jyst hear the other side of the call. Grant in System Settings — Jyst will use it when system-audio capture ships."
        ) {
            switch coordinator.systemAudio {
            case .allowed:
                allowedCheckmark
            case .denied:
                notAllowedActions { coordinator.tapSystemAudioAction() }
            case .notCheckedYet, .needed:
                Button("Open System Settings") { coordinator.tapSystemAudioAction() }
                    .controlSize(.small)
                    .frame(minWidth: 80)
            case .inProgress, .downloadingModel, .downloadPaused:
                EmptyView()
            }
        }
    }
}

private struct SpeechModelRow: View {
    @Environment(OnboardingCoordinator.self) private var coordinator

    var body: some View {
        RowFrame(
            icon: "waveform",
            title: "Speech model",
            help:
                "Transcribes your recording on this Mac. One model today; more will appear in the dropdown over time."
        ) {
            HStack(spacing: 6) {
                Menu("Parakeet 0.6B · 630 MB") {
                    Button("Parakeet 0.6B · 630 MB") {
                        // Only option in v0.1.0.
                    }
                }
                .fixedSize()
                .controlSize(.small)

                switch coordinator.speechModel {
                case .allowed:
                    allowedCheckmark
                case .needed:
                    Button("Download") { coordinator.tapModelDownload() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .frame(minWidth: 80)
                case .downloadingModel(let fraction):
                    VStack(alignment: .leading, spacing: 2) {
                        ProgressView(value: fraction)
                            .frame(width: 110)
                        Text(formatDownloadProgressMB(fraction: fraction))
                            .font(.system(size: 10))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                case .downloadPaused:
                    Button("Try again") { coordinator.tapModelDownload() }
                        .controlSize(.small)
                        .frame(minWidth: 80)
                case .inProgress, .denied, .notCheckedYet:
                    EmptyView()
                }
            }
        }
    }

    private func formatDownloadProgressMB(fraction: Double) -> String {
        let totalBytes = JystTranscription.SpeechModel.approximateDownloadBytes
        let totalMB = Int((Double(totalBytes) / 1_000_000).rounded())
        let downloadedMB = Int((Double(totalBytes) * fraction / 1_000_000).rounded())
        return "\(downloadedMB) MB of \(totalMB) MB"
    }
}

private struct SaveNotesInRow: View {
    @Environment(OnboardingCoordinator.self) private var coordinator

    var body: some View {
        RowFrame(
            icon: "folder",
            title: "Save notes in",
            titleSuffix: "Optional",
            help:
                "Where Jyst writes your Markdown notes. Pick a folder in iCloud Drive or Obsidian if you prefer."
        ) {
            HStack(spacing: 6) {
                Text(
                    coordinator.notesFolder.path.replacingOccurrences(
                        of: NSHomeDirectory(), with: "~")
                )
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 150, alignment: .trailing)
                Button("Choose…") { chooseFolder() }
                    .controlSize(.small)
                    .frame(minWidth: 80)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = coordinator.notesFolder
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            coordinator.tapChooseNotesFolder(url)
        }
    }
}

// MARK: - Row frame

private struct RowFrame<Action: View>: View {
    let icon: String
    let title: String
    let titleSuffix: String?
    let help: String
    @ViewBuilder let action: () -> Action

    init(
        icon: String,
        title: String,
        titleSuffix: String? = nil,
        help: String,
        @ViewBuilder action: @escaping () -> Action
    ) {
        self.icon = icon
        self.title = title
        self.titleSuffix = titleSuffix
        self.help = help
        self.action = action
    }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.12))
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 28, height: 28)
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                if let titleSuffix {
                    Text("· \(titleSuffix)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            action()
            Image(systemName: "info.circle")
                .font(.system(size: 13))
                .foregroundStyle(.tertiary)
                .help(help)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

// MARK: - Shared helpers

private var allowedCheckmark: some View {
    Image(systemName: "checkmark.circle.fill")
        .font(.system(size: 18))
        .foregroundStyle(.green)
        .frame(minWidth: 80)
}

/// SPEC §10.10 locked denied-state: *"the row says 'Not allowed'
/// with the amber symbol and the button becomes Open System
/// Settings."* Both the Microphone and System Audio Recording rows
/// render this composition when their status is `.denied`.
private func notAllowedActions(action: @escaping () -> Void) -> some View {
    HStack(spacing: 6) {
        HStack(spacing: 4) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
            Text("Not allowed")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
        Button("Open System Settings", action: action)
            .controlSize(.small)
            .frame(minWidth: 80)
    }
}
