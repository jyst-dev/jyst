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
// Settings app). Each labelled row uses `LabeledContent` (macOS 13+)
// so the control hugs the trailing edge the way the macOS Settings
// app does — a bare `HStack { Text; Spacer; Control }` places the
// control at the Spacer's end, not the Section card's right edge.
// Window chrome / standard close-box come from the AppKit NSWindow
// `AppDelegate.showSettingsWindow()` creates for us.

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

    /// Bumped to force a re-read of `AVCaptureDevice.authorizationStatus`
    /// after the user clicks the mic "Allow Access" button. The call is
    /// synchronous, but SwiftUI doesn't observe TCC state changes, so
    /// we need an explicit re-render trigger.
    @State private var micStatusRefresh = 0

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

    /// Injectable TCC request. Production call prompts the user via
    /// `AVCaptureDevice.requestAccess(for: .audio)` and resolves with
    /// the user's choice. A `false` result is also returned when the
    /// mic permission is already `denied` with no re-prompt available
    /// — the caller only uses this closure in the `.notCheckedYet`
    /// path to avoid showing a dead button in the denied state.
    var requestMicAuthorization: () async -> Bool = {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    var body: some View {
        Form {
            recordingSection
            notesAndAudioSection
            permissionsSection
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        // Both dimensions are fixed. Dropping `height:` crashes the
        // app on Settings open — `.formStyle(.grouped)` has an
        // ambiguous intrinsic height, and with
        // `sizingOptions = .preferredContentSize` on the hosting
        // controller the window and view keep renegotiating sizes
        // until AppKit throws inside `_postWindowNeedsUpdateConstraints`.
        // 500 pt is the current content height (3 sections, ~3 rows
        // each); when a row is added, bump this with the layout.
        .frame(width: 520, height: 500)
        .navigationTitle("Jyst Settings")
        .onAppear { refreshInputDevices() }
        .task {
            // Refresh when CoreAudio signals a hardware-change (device
            // plug/unplug, default-device change). Avoids polling and
            // picks up a USB mic plugged in while Settings is open.
            for await _ in NotificationCenter.default.notifications(
                named: .init("com.apple.audio.hardware.change"))
            {
                refreshInputDevices()
            }
        }
    }

    /// Re-enumerate inputs and reset `settings.micDeviceUID` if its
    /// value is no longer selectable in the picker — because the
    /// device was unplugged, OR because it is a virtual device the
    /// `pickableInputDevices` filter now drops. Without this, a user
    /// whose defaults carried a UID like "Microsoft Teams Audio"
    /// would see an empty Picker with no selection highlighted, while
    /// the recording pipeline silently still routed to that UID.
    private func refreshInputDevices() {
        let devices = listInputDevices()
        inputDevices = devices
        let pickable = devices.filter { $0.transport != .virtual }
        if let uid = settings.micDeviceUID,
            !pickable.contains(where: { $0.uid == uid })
        {
            settings.micDeviceUID = nil
        }
    }

    // MARK: - Recording

    @ViewBuilder
    private var recordingSection: some View {
        Section("Recording") {
            // Microphone — picker with "System default" + enumerated inputs.
            // The SPEC §6.5 AirPods caveat moves off the row into an
            // (i) popover so the row stays single-line; the picker gets
            // the full width to show long device names without clipping.
            // Virtual input devices installed by Teams/Zoom/BlackHole are
            // filtered out: they loop a user's own audio back as an "input"
            // and selecting one as a mic silently captures the wrong
            // channel.
            LabeledContent {
                // No `.frame(maxWidth:)` here — `LabeledContent` already
                // sizes the trailing column to the row's available
                // width. Constraining the Picker made it visibly
                // narrower than the "Stop after silence" picker below.
                Picker("", selection: micBinding) {
                    Text("System default").tag(String?.none)
                    ForEach(pickableInputDevices, id: \.uid) { device in
                        Text(device.name).tag(String?.some(device.uid))
                    }
                }
                .labelsHidden()
            } label: {
                HStack(spacing: 4) {
                    Text("Microphone")
                    InfoPopover(
                        text:
                            "With AirPods and other Bluetooth headphones, Jyst uses the "
                            + "Mac's built-in microphone."
                    )
                }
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

    /// `inputDevices` minus virtual devices (Microsoft Teams Audio,
    /// Zoom Audio Device, BlackHole, Loopback …). Those are output
    /// loopbacks or inter-app bridges, never the user's microphone;
    /// listing them in a mic picker is only ever a footgun.
    private var pickableInputDevices: [AudioRouteDetection.Device] {
        inputDevices.filter { $0.transport != .virtual }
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
            LabeledContent {
                HStack(spacing: 8) {
                    Text(displayedNotesFolder)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Choose…") {
                        chooseNotesFolder()
                    }
                }
            } label: {
                Text("Save notes in")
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
        // Read through `micStatusRefresh` so SwiftUI re-evaluates this
        // row when the mic Allow button updates TCC state — the
        // bump is harmless when the status is unchanged.
        let _ = micStatusRefresh
        Section("Permissions") {
            PermissionRow(
                label: "Microphone",
                status: PermissionDiagnostics.micStatus(
                    fromAuthorizationStatus: micAuthorizationStatus()),
                undecidedText: "Not granted yet",
                primaryActionLabel: "Allow Access",
                primaryActionBusyLabel: "Requesting…",
                // `requestAccess(for: .audio)` only prompts in the
                // `.notDetermined` state; on a prior deny it returns
                // immediately with `false`. Hiding the button on
                // denial avoids a dead-UI click — the user takes the
                // "Open System Settings" path instead.
                showPrimaryActionWhenDenied: false,
                openSettings: coordinator.openMicrophoneSettings,
                primaryAction: {
                    _ = await requestMicAuthorization()
                    micStatusRefresh &+= 1
                    // Re-surface Settings — the TCC prompt stole focus.
                    reactivateSettingsWindow()
                }
            )
            PermissionRow(
                label: "System Audio Recording",
                status: PermissionDiagnostics.sarStatus(
                    fromLastOutcome: settings.lastKnownSARStatus),
                undecidedText: "Not checked",
                primaryActionLabel: "Check now",
                primaryActionBusyLabel: "Checking…",
                // SAR has no pre-query API; re-checking after the user
                // flips the grant in System Settings is the only way
                // to refresh the badge without restarting a session.
                showPrimaryActionWhenDenied: true,
                openSettings: coordinator.openSystemAudioRecordingSettings,
                primaryAction: {
                    await coordinator.probeSystemAudioPermission()
                    // The SAR probe opens an AudioTap, which triggers
                    // a TCC prompt on the first grant — the prompt
                    // steals focus and macOS returns it to whichever
                    // app was behind Jyst when the prompt dismissed.
                    // Re-activate so the Settings window comes back
                    // to the front with the updated badge.
                    reactivateSettingsWindow()
                }
            )
            LabeledContent {
                CopyConsentButton()
            } label: {
                Text("Consent notice")
            }
        }
    }

    /// Bring the Settings window (and Jyst itself) back to the front
    /// after a TCC prompt or other focus-stealing modal. Safe to call
    /// if the window is already frontmost — it just re-activates the
    /// app. `.accessory` apps don't auto-reactivate after a prompt
    /// dismiss the way `.regular` apps do.
    private func reactivateSettingsWindow() {
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - Permission row

private struct PermissionRow: View {
    let label: String
    let status: PermissionDiagnostics.Status
    /// Row-specific wording for `.notCheckedYet`. Mic uses
    /// "Not granted yet" (TCC will prompt on first Start); SAR uses
    /// "Not checked" (no pre-query API, probe required).
    let undecidedText: String
    /// Button title for `primaryAction` in its idle state.
    /// Mic row: "Allow Access" (triggers the TCC prompt). SAR row:
    /// "Check now" (runs a self-tap probe).
    let primaryActionLabel: String
    /// Button title while the action is in flight.
    let primaryActionBusyLabel: String
    /// True when `primaryAction` is meaningful even if TCC is already
    /// denied. The SAR probe re-verifies the current grant and is
    /// useful after the user grants in System Settings (probe flips
    /// the badge back to green without a restart); the mic
    /// `requestAccess` path is a no-op on prior denial and must stay
    /// hidden there so the user is not given a dead button.
    let showPrimaryActionWhenDenied: Bool
    let openSettings: () -> Void
    /// If present, renders a button that runs a user-explicit
    /// permission action. Shown only when `status` is not `.allowed`,
    /// so a granted row collapses to the green badge. The denied case
    /// is gated by `showPrimaryActionWhenDenied` (see docstring).
    let primaryAction: (() async -> Void)?

    @State private var isBusy = false

    private var shouldShowPrimaryAction: Bool {
        switch status {
        case .notCheckedYet: return primaryAction != nil
        case .notAllowed: return primaryAction != nil && showPrimaryActionWhenDenied
        case .allowed: return false
        }
    }

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                statusBadge
                if let primaryAction, shouldShowPrimaryAction {
                    Button(isBusy ? primaryActionBusyLabel : primaryActionLabel) {
                        Task {
                            isBusy = true
                            await primaryAction()
                            isBusy = false
                        }
                    }
                    .disabled(isBusy)
                }
                if status == .notAllowed {
                    Button("Open System Settings", action: openSettings)
                }
            }
        } label: {
            Text(label)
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
            Text(undecidedText)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Info popover

/// Small (i) button used to park a one-line explanatory note off the
/// main row. Click to open; tap outside to close. Matches the pattern
/// macOS System Settings uses for the "ⓘ" buttons next to a toggle.
private struct InfoPopover: View {
    let text: String
    @State private var isShown = false

    var body: some View {
        Button {
            isShown.toggle()
        } label: {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $isShown, arrowEdge: .bottom) {
            // `fixedSize(horizontal: false, vertical: true)` lets the
            // popover wrap the body to the given width instead of
            // truncating to a single line (the popover would otherwise
            // inherit the label's own narrow intrinsic size).
            Text(text)
                .font(.callout)
                .multilineTextAlignment(.leading)
                .frame(width: 260, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
        }
        .help(text)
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
