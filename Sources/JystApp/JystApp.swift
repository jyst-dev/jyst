// JystApp — SwiftUI entry point for the Jyst menu bar app.
//
// This target is intentionally thin: it owns the menu-bar surface and
// delegates everything else to JystCore and JystAudio. v0.1.0 PR 2
// wires manual Lane A mic recording end-to-end; transcription arrives
// in PR 3.
//
// `MenuBarExtra` + `.menuBarExtraStyle(.window)` is the SwiftUI-native
// replacement for an `NSStatusItem` + `NSHostingView` pair. It gives us
// the popover surface SPEC §10.5 calls for, keeps the view tree pure
// SwiftUI, and tracks the system light/dark/motion settings for free.
// Passing a label View (rather than `systemImage:`) lets the tray widen
// to `[mark] ● MM:SS` while recording, per SPEC §10.4.

import SwiftUI

@main
struct JystApp: App {
    @State private var coordinator = RecordingCoordinator()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent()
                .environment(coordinator)
        } label: {
            TrayLabel(state: coordinator.state)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Menu-bar item view. SPEC §10.4:
/// - Not recording: icon only (placeholder SF Symbol until the branded
///   mark SVG lands in the release-prep PR).
/// - Recording: `[mark] ● MM:SS`. The mark stays to the left of the dot;
///   the dot is system red and steady (no blink).
private struct TrayLabel: View {
    let state: RecordingCoordinator.UIState

    var body: some View {
        switch state {
        case .recording(_, let elapsed):
            HStack(spacing: 4) {
                Image(systemName: "waveform.circle")
                Image(systemName: "circle.fill")
                    .foregroundStyle(.red)
                Text(formatElapsed(elapsed))
                    .monospacedDigit()
            }
        default:
            Image(systemName: "waveform.circle")
        }
    }
}
