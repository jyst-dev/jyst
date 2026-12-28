// SwiftUI popover for the menu-bar window. All SPEC §10.5 rows render
// here; which rows are enabled and what the primary row says depends
// on `RecordingCoordinator.state`. Copy consent notice and Settings…
// remain disabled stubs until their respective PRs.

import JystAudio
import JystCore
import JystTranscription
import SwiftUI

struct MenuBarContent: View {
    @Environment(RecordingCoordinator.self) private var coordinator

    var body: some View {
        @Bindable var binding = coordinator
        VStack(alignment: .leading, spacing: 12) {
            StateHeader(state: coordinator.state)

            // SPEC §10.5 lane rows — present during .recording. Driven
            // by the coordinator's laneHealth, which is updated on the
            // ticker from the ChannelSignalMonitor.
            if case .recording = coordinator.state {
                LaneHealthRows(
                    laneHealth: coordinator.laneHealth,
                    onOpenSystemAudioSettings: {
                        coordinator.openSystemAudioRecordingSettings()
                    }
                )
            }

            PrimaryActionButton(
                state: coordinator.state,
                onTap: { coordinator.tapPrimary() },
                onOpenSettings: { coordinator.openMicrophoneSettings() },
                onOpenSystemAudioSettings: {
                    coordinator.openSystemAudioRecordingSettings()
                },
                onDismiss: { coordinator.dismissError() },
                onDownloadModel: { coordinator.tapDownloadSpeechModel() },
                onDismissModelPrompt: { coordinator.tapDismissSpeechModelPrompt() },
                onRetryDownload: { coordinator.tapRetryDownload() },
                onCancelTranscription: { coordinator.tapCancelTranscription() },
                onDismissCallDetected: { coordinator.dismissDetectedCall() }
            )

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                NotesButton(
                    hasUnread: coordinator.latestUnreadNoteURL != nil,
                    onTap: { coordinator.tapNotes() }
                )

                Button("Copy consent notice") {
                }
                .disabled(true)
                .frame(maxWidth: .infinity, alignment: .leading)

                Button("Settings…") {
                }
                .keyboardShortcut(",")
                .disabled(true)
                .frame(maxWidth: .infinity, alignment: .leading)

                Button("Quit Jyst") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q")
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            #if DEBUG
                BuildFooter()
            #endif
        }
        .padding(16)
        .frame(width: 320, alignment: .leading)
        .onAppear { coordinator.popoverDidAppear() }
        .onDisappear { coordinator.popoverDidDisappear() }
        .confirmationDialog(
            "Discard this recording?",
            isPresented: Binding(
                get: { binding.showsDiscardConfirmation },
                set: { newValue in
                    if !newValue { coordinator.dismissDiscardConfirmation() }
                }
            ),
            titleVisibility: .visible
        ) {
            Button("Discard", role: .destructive) {
                coordinator.confirmDiscardRecording()
            }
            Button("Keep transcribing", role: .cancel) {
                coordinator.dismissDiscardConfirmation()
            }
        } message: {
            Text("The audio will be deleted and no note will be saved.")
        }
    }
}

private struct StateHeader: View {
    let state: RecordingCoordinator.UIState

    var body: some View {
        switch state {
        case .idle:
            VStack(alignment: .leading, spacing: 4) {
                Text("Ready to record")
                    .font(.headline)
                Text("Jyst will ask when a Zoom or Teams call starts.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .requestingPermission:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking microphone access…")
                    .font(.subheadline)
            }
        case .permissionDenied:
            VStack(alignment: .leading, spacing: 4) {
                Text("Microphone access needed")
                    .font(.headline)
                Text(
                    "Jyst can only record with microphone access. "
                        + "Open System Settings to grant it, then try again."
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        case .systemAudioRecordingDenied:
            VStack(alignment: .leading, spacing: 4) {
                Text("System audio access needed")
                    .font(.headline)
                Text(
                    "Jyst needs System Audio Recording access to hear "
                        + "the other side of a Zoom or Teams call. "
                        + "Open System Settings to grant it, then try again."
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        case .startingUp:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Starting…")
                    .font(.subheadline)
            }
        case .callDetected(let bundleIdentifier):
            VStack(alignment: .leading, spacing: 4) {
                Text(callDetectedHeadline(for: bundleIdentifier))
                    .font(.headline)
                Text("Would you like to record this call?")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .recording(_, let elapsed, let bundleIdentifier):
            VStack(alignment: .leading, spacing: 4) {
                Text(recordingHeadline(for: bundleIdentifier))
                    .font(.headline)
                Text(formatElapsed(elapsed))
                    .font(.title3)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        case .stopping:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Stopping…")
                    .font(.subheadline)
            }
        case .speechModelNeeded(_, let bytes):
            VStack(alignment: .leading, spacing: 4) {
                Text("Waiting for the speech model")
                    .font(.headline)
                Text(
                    "Your recording is saved. Download the speech model "
                        + "(\(formatMegabytes(bytes))) to turn it into a note."
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        case .downloadingModel(_, let progress):
            VStack(alignment: .leading, spacing: 6) {
                Text("Downloading speech model")
                    .font(.headline)
                ProgressView(value: progress)
                Text(
                    formatDownloadProgress(
                        fraction: progress,
                        totalBytes: JystTranscription.SpeechModel.approximateDownloadBytes
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
        case .downloadPaused:
            VStack(alignment: .leading, spacing: 4) {
                Text("Download paused")
                    .font(.headline)
                // SPEC §10.10 locks this copy.
                Text("Download paused. Check your internet connection.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .transcribing:
            VStack(alignment: .leading, spacing: 6) {
                Text("Transcribing")
                    .font(.headline)
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Both lanes are being transcribed on this Mac.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .nothingRecorded:
            Text("Nothing recorded")
                .font(.headline)
        case .error(let message):
            VStack(alignment: .leading, spacing: 4) {
                Text("Something went wrong")
                    .font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// SPEC §10.5 lane rows for the active recording state. Two rows: You
/// (Lane A, microphone) and Others (Lane B, call app). When a channel
/// goes silent while the other is active, the row flips to the amber
/// warning variant with the hedged "No sound arriving" copy from SPEC
/// §10.9 — we can't tell "denied" from "broken/desynced" without a TCC
/// preflight, so the broken/desynced wording covers both cases.
private struct LaneHealthRows: View {
    let laneHealth: ChannelSignalMonitor.State
    let onOpenSystemAudioSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LaneRow(
                title: "You",
                state: laneHealth.laneA,
                deniedAction: nil
            )
            if laneHealth.laneB != .notApplicable {
                LaneRow(
                    title: "Others",
                    state: laneHealth.laneB,
                    deniedAction: ("Open System Settings", onOpenSystemAudioSettings)
                )
            }
        }
    }
}

private struct LaneRow: View {
    let title: String
    let state: ChannelSignalMonitor.LaneState
    let deniedAction: (label: String, action: () -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            indicator
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline)
                if state == .silent {
                    Text("No sound arriving")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let action = deniedAction {
                        Button(action.label, action: action.action)
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var indicator: some View {
        switch state {
        case .hasSignal:
            Image(systemName: "circle.fill")
                .font(.caption2)
                .foregroundStyle(.secondary)
        case .silent:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.orange)
        case .notApplicable:
            EmptyView()
        }
    }
}

private struct PrimaryActionButton: View {
    let state: RecordingCoordinator.UIState
    let onTap: () -> Void
    let onOpenSettings: () -> Void
    let onOpenSystemAudioSettings: () -> Void
    let onDismiss: () -> Void
    let onDownloadModel: () -> Void
    let onDismissModelPrompt: () -> Void
    let onRetryDownload: () -> Void
    let onCancelTranscription: () -> Void
    let onDismissCallDetected: () -> Void

    var body: some View {
        switch state {
        case .idle, .nothingRecorded:
            Button("Start recording", action: onTap)
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .callDetected:
            // SPEC §10.5: two buttons, Record primary + Not now
            // secondary. "Not now" dismisses the prompt for this
            // call only (coordinator tracks the dismissal by
            // call id).
            HStack {
                Button("Record", action: onTap)
                    .buttonStyle(.borderedProminent)
                Button("Not now", action: onDismissCallDetected)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .recording:
            Button("Stop", action: onTap)
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .permissionDenied:
            Button("Open System Settings", action: onOpenSettings)
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .systemAudioRecordingDenied:
            // Two buttons — SAR has no pre-query API so the popover can
            // not auto-detect that the user has granted it in Settings.
            // Try again hits `tapPrimary` to re-probe via a fresh tap.
            HStack {
                Button("Open System Settings", action: onOpenSystemAudioSettings)
                    .buttonStyle(.borderedProminent)
                Button("Try again", action: onTap)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .error:
            Button("Dismiss", action: onDismiss)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .speechModelNeeded:
            HStack {
                Button("Download", action: onDownloadModel)
                    .buttonStyle(.borderedProminent)
                Button("Not now", action: onDismissModelPrompt)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .downloadPaused:
            Button("Try again", action: onRetryDownload)
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .transcribing:
            Button("Cancel", action: onCancelTranscription)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .requestingPermission, .startingUp, .stopping, .downloadingModel:
            EmptyView()
        }
    }
}

/// SPEC §10.5 call-detected header. Returns the full headline as a
/// single string so a future client added to
/// `CallTargetDetector.supportedBundleIDs` without a matching case
/// here falls back to a grammatical "Call detected" rather than the
/// ungrammatical "Call call detected" a naïve concatenation would
/// produce.
private func callDetectedHeadline(for bundleIdentifier: String) -> String {
    switch bundleIdentifier {
    case "us.zoom.xos": return "Zoom call detected"
    case "com.microsoft.teams2": return "Teams call detected"
    default: return "Call detected"
    }
}

/// SPEC §10.5 recording header. "Recording Zoom" / "Recording Teams"
/// when a call client was detected at Start time; plain "Recording"
/// for manual starts with no detected client (bundleIdentifier nil)
/// AND for a future unknown client — same rationale as
/// `callDetectedHeadline`'s fallback.
private func recordingHeadline(for bundleIdentifier: String?) -> String {
    guard let bundleIdentifier else { return "Recording" }
    switch bundleIdentifier {
    case "us.zoom.xos": return "Recording Zoom"
    case "com.microsoft.teams2": return "Recording Teams"
    default: return "Recording"
    }
}

/// The Notes row in the lower utility stack. A blue filled dot before
/// the label when there's a note the user has not yet opened, else
/// just the label. Click behavior lives in `tapNotes` on the
/// coordinator — opens Finder selecting the unread note if present,
/// else opens the notes folder.
private struct NotesButton: View {
    let hasUnread: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                if hasUnread {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                }
                Text("Notes")
            }
        }
        .accessibilityLabel(hasUnread ? "Notes, new note" : "Notes")
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// SPEC §10.4: MM:SS under one hour, H:MM:SS at one hour, HH:MM:SS at
/// ten hours. Width therefore changes at 1h and 10h — monospaced digits
/// handle it smoothly within each tier.
func formatElapsed(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds))
    let s = total % 60
    let m = (total / 60) % 60
    let h = total / 3_600
    if h >= 10 { return String(format: "%02d:%02d:%02d", h, m, s) }
    if h >= 1 { return String(format: "%d:%02d:%02d", h, m, s) }
    return String(format: "%02d:%02d", m, s)
}

/// Rounded to the nearest 10 MB per SPEC §10.10.
private func formatMegabytes(_ bytes: Int64) -> String {
    let mb = (Double(bytes) / 1_000_000 / 10).rounded() * 10
    return "\(Int(mb)) MB"
}

/// SPEC §10.10: "Show real progress in MB … size always shown".
/// Renders e.g. `"270 MB of 630 MB"`.
private func formatDownloadProgress(fraction: Double, totalBytes: Int64) -> String {
    let totalMB = Int((Double(totalBytes) / 1_000_000).rounded())
    let downloadedMB = Int((Double(totalBytes) * fraction / 1_000_000).rounded())
    return "\(downloadedMB) MB of \(totalMB) MB"
}

/// Resolves the running binary's version + build time so a smoke-tester
/// can tell at a glance which binary they just launched. The build time
/// is the mtime of `Contents/MacOS/Jyst` inside the current `.app`, which
/// Xcode rewrites on every incremental link — more reliable than
/// `CFBundleVersion` (which we don't currently bump) and needs no
/// project-file changes (hand-rolled pbxproj UUIDs, see CLAUDE.md).
private enum BuildInfo {
    static let versionAndBuildTime: String = {
        let version =
            Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let executableURL = Bundle.main.executableURL
        let mtime = executableURL.flatMap {
            try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate]
                as? Date
        }
        guard let mtime else {
            return "v\(version)"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return "v\(version) · built \(formatter.string(from: mtime))"
    }()
}

private struct BuildFooter: View {
    var body: some View {
        Text(BuildInfo.versionAndBuildTime)
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
