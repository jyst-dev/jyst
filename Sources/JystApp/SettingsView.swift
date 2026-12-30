// SwiftUI view for the Jyst Settings window (SPEC §10.9, Issue #46).
//
// One `Form` with three sections: Recording, Notes and audio,
// Permissions. Frozen against
// `docs/design/settings-light.png` / `settings-dark.png`.
// All rows bind through `SettingsStore` so changes apply immediately
// — there is no Save button.
//
// `.formStyle(.grouped)` gives the stacked card look from the mocks
// (single-column, visually grouped sections, matching the system
// Settings app). Window chrome / standard close-box come from the
// enclosing `Settings { }` scene in `JystApp.swift`.

import AVFoundation
import AppKit
import JystAppCore
import JystAudio
import JystCore
import JystTranscription
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Bindable var settings: SettingsStore
    @Environment(RecordingCoordinator.self) private var coordinator

    /// Enumerated input devices, refreshed on appearance and on
    /// CoreAudio hardware-change notifications. Held in `@State` so
    /// we don't hit CoreAudio on every re-render.
    @State private var inputDevices: [AudioRouteDetection.Device] = []

    /// Injectable so tests / previews don't have to touch CoreAudio.
    /// Production call reads `AudioRouteDetection.allInputDevices()`.
    var listInputDevices: () -> [AudioRouteDetection.Device] = {
        (try? AudioRouteDetection.allInputDevices()) ?? []
    }

    /// Injectable mic-TCC query. Production call reads
    /// `AVCaptureDevice.authorizationStatus(for: .audio)`.
    var micAuthorizationStatus: () -> PermissionDiagnostics.MicAuthorizationStatus = {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined: return .notDetermined
        case .denied, .restricted: return .denied
        case .authorized: return .authorized
        @unknown default: return .denied
        }
    }

    var body: some View {
        Form {
            recordingSection
            notesAndAudioSection
            permissionsSection
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(width: 520, height: 560)
        .navigationTitle("Jyst Settings")
        .onAppear { inputDevices = listInputDevices() }
        .task {
            // Refresh when CoreAudio signals a hardware-change (device
            // plug/unplug, default-device change). Avoids polling and
            // picks up a USB mic plugged in while Settings is open.
            for await _ in NotificationCenter.default.notifications(
                named: .init("com.apple.audio.hardware.change"))
            {
                inputDevices = listInputDevices()
            }
        }
    }

    // MARK: - Recording

    @ViewBuilder
    private var recordingSection: some View {
        Section("Recording") {
            // Microphone — picker with "System default" + enumerated inputs.
            // Caption underneath explains the AirPods guard (SPEC §6.5).
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Microphone")
                    Spacer()
                    Picker("", selection: micBinding) {
                        Text("System default").tag(String?.none)
                        ForEach(inputDevices, id: \.uid) { device in
                            Text(device.name).tag(String?.some(device.uid))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                }
                Text(
                    "With AirPods and other Bluetooth headphones, Jyst uses the "
                        + "Mac's built-in microphone."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
            }

            Toggle(
                "Start recording automatically when a call is detected",
                isOn: $settings.startAutomaticallyOnCall
            )

            Picker("Stop after silence", selection: $settings.stopAfterSilenceSeconds) {
                ForEach(SettingsStore.stopAfterSilenceChoices, id: \.self) { seconds in
                    Text(stopAfterSilenceLabel(seconds)).tag(seconds)
                }
            }
        }
    }

    private var micBinding: Binding<String?> {
        Binding(
            get: { settings.micDeviceUID },
            set: { settings.micDeviceUID = $0 }
        )
    }

    private func stopAfterSilenceLabel(_ seconds: Int) -> String {
        switch seconds {
        case 30: return "30 seconds"
        case 60: return "60 seconds"
        case 120: return "2 minutes"
        case 300: return "5 minutes"
        default: return "\(seconds) seconds"
        }
    }

    // MARK: - Notes and audio

    @ViewBuilder
    private var notesAndAudioSection: some View {
        Section("Notes and audio") {
            HStack(alignment: .firstTextBaseline) {
                Text("Save notes in")
                Spacer()
                Text(displayedNotesFolder)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Choose…") {
                    chooseNotesFolder()
                }
            }

            // "Delete recordings" + "Notes are always kept." caption
            // land in a follow-up PR together with the retention
            // cleanup job that actually enforces the policy. Showing
            // a disabled control here would make a promise we don't
            // yet honor (Issue #46, Option A scope).

            SpeechModelRow(coordinator: coordinator)
        }
    }

    private var displayedNotesFolder: String {
        if let path = settings.notesFolderPath, !path.isEmpty {
            return abbreviatedPath(path)
        }
        return abbreviatedPath((try? NotesDirectory.defaultPath().path) ?? "~/Documents/Jyst")
    }

    private func abbreviatedPath(_ raw: String) -> String {
        (raw as NSString).abbreviatingWithTildeInPath
    }

    private func chooseNotesFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Pick a folder for Jyst notes. Existing notes are not moved."
        if let current = settings.notesFolderPath {
            panel.directoryURL = URL(fileURLWithPath: current)
        }
        if panel.runModal() == .OK, let url = panel.url {
            settings.notesFolderPath = url.path
        }
    }

    // MARK: - Permissions

    @ViewBuilder
    private var permissionsSection: some View {
        Section("Permissions") {
            PermissionRow(
                label: "Microphone",
                status: PermissionDiagnostics.micStatus(
                    fromAuthorizationStatus: micAuthorizationStatus()),
                openSettings: coordinator.openMicrophoneSettings
            )
            PermissionRow(
                label: "System Audio Recording",
                status: PermissionDiagnostics.sarStatus(
                    fromLastOutcome: settings.lastKnownSARStatus),
                openSettings: coordinator.openSystemAudioRecordingSettings
            )
            HStack(alignment: .firstTextBaseline) {
                Text("Consent notice")
                Spacer()
                CopyConsentButton()
            }
        }
    }
}

// MARK: - Permission row

private struct PermissionRow: View {
    let label: String
    let status: PermissionDiagnostics.Status
    let openSettings: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
            Spacer()
            statusBadge
            if status == .notAllowed {
                Button("Open System Settings", action: openSettings)
            }
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch status {
        case .allowed:
            Label("Allowed", systemImage: "checkmark.circle.fill")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.green)
        case .notAllowed:
            Label("Not allowed", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.orange)
        case .notCheckedYet:
            Text("Not checked yet")
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Copy consent button

private struct CopyConsentButton: View {
    @State private var showingCopiedFlash = false
    @State private var revertTask: Task<Void, Never>?

    var body: some View {
        Button(showingCopiedFlash ? "Copied to clipboard" : "Copy consent notice") {
            copy()
        }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ConsentNotice.text, forType: .string)
        showingCopiedFlash = true
        revertTask?.cancel()
        revertTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled {
                showingCopiedFlash = false
            }
        }
    }
}

// MARK: - Speech model row

/// Reflects the speech-model state out of `RecordingCoordinator`.
/// Status-only in this PR: Ready / downloading-progress / size-pending.
/// The Settings mock in `docs/design/settings-light.png` shows a
/// Download button here, but triggering it from Settings requires a
/// standalone (session-less) path through `RecordingCoordinator` —
/// `tapDownloadSpeechModel` today is gated on `.speechModelNeeded`,
/// which only arises after Stop. Users get the model through the
/// Start → Download flow instead, and this row updates to "Ready"
/// when the download finishes. A standalone trigger is a follow-up.
private struct SpeechModelRow: View {
    let coordinator: RecordingCoordinator

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Speech model")
            Spacer()
            if SpeechModel.isDownloaded() && DiarizationModel.isDownloaded() {
                Label("Ready", systemImage: "checkmark.circle.fill")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(.green)
            } else if case .downloadingModel(_, let progress) = coordinator.state {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .frame(width: 160)
                Text("\(Int(progress * 100)) %")
                    .foregroundStyle(.secondary)
            } else {
                Text("Not downloaded — \(approximateDownloadSizeText())")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func approximateDownloadSizeText() -> String {
        let bytes = RecordingCoordinator.combinedModelDownloadBytes
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}

// MARK: - Preview

#if DEBUG
    #Preview("Everything working") {
        // Preview-only suite so Xcode's Live Preview doesn't write
        // to the real user's `dev.jyst.*` keys.
        let defaults = UserDefaults(suiteName: "dev.jyst.SettingsPreview")!
        defaults.removePersistentDomain(forName: "dev.jyst.SettingsPreview")
        let store = SettingsStore(defaults: defaults)
        return SettingsView(settings: store)
            .environment(RecordingCoordinator(settings: store))
    }
#endif
