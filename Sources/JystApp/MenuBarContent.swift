// SwiftUI popover for the menu-bar window. All SPEC §10.5 Idle rows
// render here; which rows are enabled and what the primary row says
// depends on `RecordingCoordinator.state`. Copy consent notice and
// Settings… remain disabled stubs until their respective PRs.

import JystAudio
import JystCore
import SwiftUI

struct MenuBarContent: View {
    @Environment(RecordingCoordinator.self) private var coordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StateHeader(state: coordinator.state)

            PrimaryActionButton(
                state: coordinator.state,
                onTap: { coordinator.tapPrimary() },
                onOpenSettings: { coordinator.openMicrophoneSettings() },
                onDismiss: { coordinator.dismissError() }
            )

            Divider()

            VStack(alignment: .leading, spacing: 6) {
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
        }
        .padding(16)
        .frame(width: 280, alignment: .leading)
        .onAppear { coordinator.popoverDidAppear() }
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
        case .startingUp:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Starting…")
                    .font(.subheadline)
            }
        case .recording(_, let elapsed):
            VStack(alignment: .leading, spacing: 4) {
                Text("Recording")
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

private struct PrimaryActionButton: View {
    let state: RecordingCoordinator.UIState
    let onTap: () -> Void
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        switch state {
        case .idle:
            Button("Start recording", action: onTap)
                .buttonStyle(.borderedProminent)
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
        case .error:
            Button("Dismiss", action: onDismiss)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .requestingPermission, .startingUp, .stopping:
            EmptyView()
        }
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
