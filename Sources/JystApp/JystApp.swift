// JystApp — SwiftUI entry point for the Jyst menu bar app.
//
// This target is intentionally thin: it owns the menu-bar surface and
// delegates everything else to JystCore and JystAudio.
//
// `MenuBarExtra` + `.menuBarExtraStyle(.window)` is the SwiftUI-native
// replacement for an `NSStatusItem` + `NSHostingView` pair. It gives us
// the popover surface SPEC §10.5 calls for, keeps the view tree pure
// SwiftUI, and tracks the system light/dark/motion settings for free.
// Passing a label View (rather than `systemImage:`) lets the tray widen
// to `[mark] ● MM:SS` while recording, per SPEC §10.4.
//
// The Getting Started window (SPEC §10.10) is hosted via AppKit in
// `AppDelegate` — SwiftUI's `Window` scene does not auto-open at
// launch on macOS 14 the way we need it to, so an explicit NSWindow
// gives us a predictable lifecycle. See `OnboardingWindow.swift`.

import AppKit
import SwiftUI

@main
struct JystApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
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

/// Hosts the Getting Started window when the app launches for the
/// first time. The flag lives in `UserDefaults`
/// (`OnboardingCoordinator.onboardingCompletedKey`) and is written by
/// the window's Done button. Developers can re-trigger the window by
/// running `defaults delete dev.jyst.Jyst onboardingCompleted` before
/// relaunching — see `CONTRIBUTING.md`.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var onboardingWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let completed =
            UserDefaults.standard.bool(forKey: OnboardingCoordinator.onboardingCompletedKey)
        if !completed { showOnboarding() }
    }

    private func showOnboarding() {
        let coordinator = OnboardingCoordinator()
        let root = OnboardingWindow(onDone: { [weak self] in
            self?.closeOnboarding()
        })
        .environment(coordinator)

        let hosting = NSHostingController(rootView: root)
        hosting.sizingOptions = .preferredContentSize

        let window = NSWindow(contentViewController: hosting)
        window.title = "Getting started"
        window.styleMask = [.titled, .closable]
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
        onboardingWindow = window
    }

    private func closeOnboarding() {
        onboardingWindow?.close()
        onboardingWindow = nil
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
