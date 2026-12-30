// SwiftUI popover for the menu-bar window. All SPEC §10.5 rows render
// here; which rows are enabled and what the primary row says depends
// on `RecordingCoordinator.state`.
//
// Styling follows Issue #39: text-only rows, native-menu feel,
// dividers between logical sections, keyboard shortcuts right-aligned.
// No icons on rows. The `.callDetected` state renders a compact tree
// with only the two decisions (Start recording + Not now) — all
// utility rows are suppressed while a prompt is up so the user is not
// distracted mid-call-join.

import AppKit
import JystAppCore
import JystAudio
import JystCore
import JystTranscription
import SwiftUI

struct MenuBarContent: View {
    @Environment(RecordingCoordinator.self) private var coordinator

    var body: some View {
        @Bindable var binding = coordinator
        VStack(alignment: .leading, spacing: 0) {
            if case .callDetected = coordinator.state {
                compactCallDetectedTree
            } else {
                fullMenuTree
            }
        }
        .padding(.vertical, 6)
        // Shrink the popover to its widest row (plus the 12pt row
        // padding) instead of a fixed 280 pt. `fixedSize` collapses
        // Spacer in each `MenuRow` so the HStack reports its intrinsic
        // Text + trailing width; `minWidth` stops the compact tree
        // ("Nothing recorded") from looking cramped.
        .frame(minWidth: 200, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
        // SPEC §10.5 / Issue #39: hover anywhere in the popover
        // pauses the countdown. Attached to the outer container so
        // moving over the state header or the Start recording row
        // counts, not only the Not now row. No-op on any state
        // other than `.callDetected` (coordinator short-circuits).
        .onHover { entered in
            coordinator.callDetectedHoverChanged(entered: entered)
        }
        // Appear/disappear hooks live on `StatusItemController` via
        // `NSPopoverDelegate` — SwiftUI's `.onAppear`/`.onDisappear`
        // also fire but at slightly different moments; using only the
        // delegate guarantees one callback per real popover show/close
        // (SPEC §10.5 timer + `.nothingRecorded` one-shot flag).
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

    // MARK: - Compact tree: .callDetected

    @ViewBuilder
    private var compactCallDetectedTree: some View {
        StateHeader(state: coordinator.state)
            .padding(.horizontal, 12)
            .padding(.bottom, 4)

        MenuDivider()

        MenuRow(label: "Start recording", role: .destructive) {
            coordinator.tapPrimary()
        }
        MenuRow(
            label: "Not now",
            role: .muted,
            trailing: {
                AnyView(
                    CountdownText(
                        seconds: coordinator.callDetectedCountdownSeconds))
            },
            action: { coordinator.dismissDetectedCall() }
        )
    }

    // MARK: - Full tree: every state except .callDetected

    @ViewBuilder
    private var fullMenuTree: some View {
        // The subtle "Ready to record · Jyst will ask when…" header
        // is intentionally dropped for `.idle`. Jyst runs always-on
        // and the Start recording row speaks for itself; a quiet
        // header just added width and visual noise. Non-idle states
        // that genuinely need to communicate what's happening
        // (Recording Zoom + timer, Transcribing, Download paused,
        // error states) still render their `StateHeader`.
        if headerIsVisible(for: coordinator.state) {
            StateHeader(
                state: coordinator.state,
                isQuittingAfterNote: coordinator.isQuittingAfterNote
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
        }

        if primaryActionIsVisible(for: coordinator.state) {
            // Divider only pairs with a header above it; in `.idle`
            // the header is hidden and the primary action is the
            // first content row, so an unanchored divider would look
            // orphaned at the top of the menu.
            if headerIsVisible(for: coordinator.state) {
                MenuDivider()
            }
            PrimaryActionRows(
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
                onCancelTranscription: { coordinator.tapCancelTranscription() }
            )
        }

        MenuDivider()

        MenuRow(
            label: "Notes",
            role: .utility,
            trailing: {
                AnyView(
                    UnreadDot(visible: coordinator.latestUnreadNoteURL != nil))
            },
            action: { coordinator.tapNotes() }
        )
        CopyConsentNoticeRow()
        MenuRow(label: "Settings…", role: .utility) {
            openSettingsWindow()
        }

        MenuDivider()

        MenuRow(label: "Quit Jyst", role: .utility) {
            NSApplication.shared.terminate(nil)
        }
    }

    /// Asks `AppDelegate` to open the Settings window (owned there as
    /// a plain `NSWindow` — see `RecordingCoordinator.onShouldPresentSettingsWindow`
    /// for why we route around SwiftUI's `Settings { }` scene), then
    /// dismisses the popover. The popover uses `.applicationDefined`
    /// behaviour, so activating another window does not close it.
    private func openSettingsWindow() {
        coordinator.onShouldPresentSettingsWindow?()
        coordinator.onShouldDismissPopover?()
    }

    /// The idle state header is intentionally dropped — Jyst is
    /// always-on and the Start recording row is self-explanatory.
    /// Every other state uses the header to say what's happening
    /// (Recording Zoom + timer, Transcribing, Download paused,
    /// error copy, denied permissions, etc.).
    private func headerIsVisible(for state: RecordingCoordinator.UIState) -> Bool {
        switch state {
        case .idle:
            return false
        default:
            return true
        }
    }

    /// SPEC §10.5: the primary action row vanishes when the state
    /// has no action (requestingPermission, startingUp, stopping,
    /// downloadingModel). Keeps the menu from showing an empty
    /// spacer under the state header during those transitions.
    private func primaryActionIsVisible(for state: RecordingCoordinator.UIState) -> Bool {
        switch state {
        case .requestingPermission, .startingUp, .stopping, .downloadingModel:
            return false
        default:
            return true
        }
    }
}

// MARK: - MenuRow

/// Native-menu-style row. Full-width tap target, hover highlight,
/// text-only label, optional trailing slot (shortcut glyph, timer,
/// dot). Four roles cover every primary action and utility row.
struct MenuRow: View {
    enum Role {
        case primary
        case destructive
        case utility
        case muted
        case disabled
    }

    let label: String
    let role: Role
    let trailing: (() -> AnyView)?
    let action: () -> Void

    init(
        label: String,
        role: Role,
        trailing: (() -> AnyView)? = nil,
        action: @escaping () -> Void
    ) {
        self.label = label
        self.role = role
        self.trailing = trailing
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(label)
                    .font(.body)
                    .fontWeight(fontWeight)
                    .foregroundStyle(foregroundStyle)
                Spacer()
                if let trailing {
                    trailing()
                }
            }
            .contentShape(Rectangle())
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .buttonStyle(MenuRowButtonStyle())
        .disabled(role == .disabled)
    }

    private var fontWeight: Font.Weight {
        switch role {
        case .primary, .destructive: return .semibold
        default: return .regular
        }
    }

    private var foregroundStyle: AnyShapeStyle {
        switch role {
        case .primary: return AnyShapeStyle(Color.accentColor)
        case .destructive: return AnyShapeStyle(Color.red)
        case .utility: return AnyShapeStyle(HierarchicalShapeStyle.primary)
        case .muted: return AnyShapeStyle(HierarchicalShapeStyle.secondary)
        case .disabled: return AnyShapeStyle(HierarchicalShapeStyle.tertiary)
        }
    }
}

/// Native-looking hover + press backgrounds. `makeBody` renders only
/// `configuration.label`, so SwiftUI's default button chrome is
/// suppressed without needing `.plain` at the call site — the result
/// is a rectangular highlight that mirrors `NSMenu` item appearance.
/// Hover + press backgrounds are suppressed when the enclosing
/// `MenuRow` has `role == .disabled` (which calls `.disabled(true)`,
/// flipping `@Environment(\.isEnabled)` to false) — native NSMenu
/// items don't light up on hover when they're greyed out.
private struct MenuRowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(backgroundStyle(for: configuration))
                    .padding(.horizontal, 6)
            )
            .onHover { entered in
                guard isEnabled else { return }
                isHovering = entered
            }
    }

    private func backgroundStyle(for configuration: Configuration) -> AnyShapeStyle {
        guard isEnabled else { return AnyShapeStyle(Color.clear) }
        if configuration.isPressed {
            return AnyShapeStyle(HierarchicalShapeStyle.quaternary)
        }
        if isHovering {
            return AnyShapeStyle(HierarchicalShapeStyle.quinary)
        }
        return AnyShapeStyle(Color.clear)
    }
}

// MARK: - CountdownText (SPEC §10.5 / Issue #39)

/// Renders `28s` with monospaced digits and secondary color. Hidden
/// whenever `seconds` is nil — hover pause clears the value in the
/// coordinator, so an empty trailing slot is the correct render.
struct CountdownText: View {
    let seconds: Int?

    var body: some View {
        if let seconds {
            Text("\(seconds)s")
                .font(.body)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        } else {
            EmptyView()
        }
    }
}

/// Trailing unread-note dot for the Notes row. SPEC §10.5 (Issue #39):
/// moved from leading to trailing to match native "available" dots.
private struct UnreadDot: View {
    let visible: Bool

    var body: some View {
        if visible {
            Circle()
                .fill(Color.accentColor)
                .frame(width: 6, height: 6)
                .accessibilityLabel("New note")
        } else {
            EmptyView()
        }
    }
}

/// Hairline divider between logical sections. Full-width, with
/// enough vertical breathing room to match native menu spacing.
private struct MenuDivider: View {
    var body: some View {
        Divider()
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
    }
}

// MARK: - PrimaryActionRows

/// Emits the right primary-action `MenuRow`(s) for the given state.
/// Separated from `MenuBarContent.body` to keep the main switch
/// readable; `.callDetected` is handled inline in the compact tree.
private struct PrimaryActionRows: View {
    let state: RecordingCoordinator.UIState
    let onTap: () -> Void
    let onOpenSettings: () -> Void
    let onOpenSystemAudioSettings: () -> Void
    let onDismiss: () -> Void
    let onDownloadModel: () -> Void
    let onDismissModelPrompt: () -> Void
    let onRetryDownload: () -> Void
    let onCancelTranscription: () -> Void

    var body: some View {
        switch state {
        case .idle, .nothingRecorded:
            MenuRow(label: "Start recording", role: .destructive, action: onTap)
        case .callDetected:
            // Handled in MenuBarContent.compactCallDetectedTree.
            EmptyView()
        case .recording:
            MenuRow(label: "Stop", role: .destructive, action: onTap)
        case .permissionDenied:
            MenuRow(label: "Open System Settings", role: .primary, action: onOpenSettings)
        case .systemAudioRecordingDenied:
            MenuRow(label: "Open System Settings", role: .primary) {
                onOpenSystemAudioSettings()
            }
            MenuRow(label: "Try again", role: .utility, action: onTap)
        case .error:
            MenuRow(label: "Dismiss", role: .utility, action: onDismiss)
        case .speechModelNeeded:
            MenuRow(label: "Download", role: .primary, action: onDownloadModel)
            MenuRow(label: "Not now", role: .utility, action: onDismissModelPrompt)
        case .downloadPaused:
            MenuRow(label: "Try again", role: .primary, action: onRetryDownload)
        case .transcribing:
            MenuRow(label: "Cancel", role: .utility, action: onCancelTranscription)
        case .requestingPermission, .startingUp, .stopping, .downloadingModel:
            EmptyView()
        }
    }
}

// MARK: - CopyConsentNoticeRow (Issue #39 item 6)

/// Clicking copies the SPEC §10.2 consent text to the clipboard and
/// flashes the row label to "Copied to clipboard" for 1.5 s. No icon,
/// no toast — the in-row text swap is the entire feedback.
private struct CopyConsentNoticeRow: View {
    @State private var showingCopiedFlash = false
    @State private var revertTask: Task<Void, Never>?

    var body: some View {
        MenuRow(
            label: showingCopiedFlash ? "Copied to clipboard" : "Copy consent notice",
            role: showingCopiedFlash ? .muted : .utility
        ) {
            copyConsentNotice()
        }
    }

    private func copyConsentNotice() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(consentNoticeText, forType: .string)
        showingCopiedFlash = true
        // Cancel any in-flight revert so a rapid second click gives
        // the user the full 1.5 s of feedback from the most recent
        // copy, not whatever was left on the older task's clock.
        revertTask?.cancel()
        revertTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled {
                showingCopiedFlash = false
            }
        }
    }

    // SPEC §10.2 — verbatim-locked consent notice copy. The string
    // lives in `JystAppCore.ConsentNotice` so Settings reuses the
    // same text without re-locking it in two places.
    private var consentNoticeText: String {
        ConsentNotice.text
    }
}

// MARK: - State header

private struct StateHeader: View {
    let state: RecordingCoordinator.UIState
    var isQuittingAfterNote = false

    var body: some View {
        switch state {
        case .idle:
            headline("Ready to record", subtitle: "Jyst will ask when a Zoom or Teams call starts.")
        case .requestingPermission:
            inlineProgress("Checking microphone access…")
        case .permissionDenied:
            headline(
                "Microphone access needed",
                subtitle:
                    "Jyst can only record with microphone access. Open System Settings to grant it, then try again."
            )
        case .systemAudioRecordingDenied:
            headline(
                "System audio access needed",
                subtitle:
                    "Jyst needs System Audio Recording access to hear the other side of a Zoom or Teams call. Open System Settings to grant it, then try again."
            )
        case .startingUp:
            inlineProgress("Starting…")
        case .callDetected(let bundleIdentifier):
            headline(callDetectedHeadline(for: bundleIdentifier), subtitle: nil)
        case .recording(_, let elapsed, let bundleIdentifier):
            VStack(alignment: .leading, spacing: 2) {
                Text(recordingHeadline(for: bundleIdentifier))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(formatElapsed(elapsed))
                    .font(.title3)
                    .monospacedDigit()
            }
        case .stopping:
            inlineProgress("Stopping…")
        case .speechModelNeeded(_, let bytes):
            headline(
                "Waiting for the speech models",
                subtitle:
                    "Your recording is saved. Download the speech models (\(formatMegabytes(bytes))) to turn it into a note."
            )
        case .downloadingModel(_, let progress):
            VStack(alignment: .leading, spacing: 6) {
                Text("Downloading speech models")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                ProgressView(value: progress)
                Text(
                    formatDownloadProgress(
                        fraction: progress,
                        totalBytes: RecordingCoordinator.combinedModelDownloadBytes
                    )
                )
                .font(.caption)
                .foregroundStyle(.tertiary)
                .monospacedDigit()
            }
        case .downloadPaused:
            headline(
                "Download paused",
                // SPEC §10.10 locks this copy.
                subtitle: "Download paused. Check your internet connection."
            )
        case .transcribing:
            VStack(alignment: .leading, spacing: 4) {
                Text("Transcribing")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(
                        isQuittingAfterNote
                            ? "Jyst will quit when the note is saved."
                            : "Both lanes are being transcribed on this Mac."
                    )
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .nothingRecorded:
            Text("Nothing recorded")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        case .error(let message):
            headline("Something went wrong", subtitle: message)
        }
    }

    @ViewBuilder
    private func headline(_ title: String, subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func inlineProgress(_ label: String) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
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

/// SPEC §10.5 recording header.
private func recordingHeadline(for bundleIdentifier: String?) -> String {
    guard let bundleIdentifier else { return "Recording" }
    switch bundleIdentifier {
    case "us.zoom.xos": return "Recording Zoom"
    case "com.microsoft.teams2": return "Recording Teams"
    default: return "Recording"
    }
}

/// SPEC §10.4: MM:SS under one hour, H:MM:SS at one hour, HH:MM:SS at
/// ten hours.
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
private func formatDownloadProgress(fraction: Double, totalBytes: Int64) -> String {
    let totalMB = Int((Double(totalBytes) / 1_000_000).rounded())
    let downloadedMB = Int((Double(totalBytes) * fraction / 1_000_000).rounded())
    return "\(downloadedMB) MB of \(totalMB) MB"
}
