// AppKit-backed replacement for SwiftUI's `MenuBarExtra` scene.
// Owns the `NSStatusItem` + `NSPopover` pair that render the menu-bar
// surface. The popover content and the tray label are still pure
// SwiftUI — this controller is only the host that gives us a
// programmatic `showPopover()` entry point, which `MenuBarExtra` on
// macOS 14 does not expose (see also the Issue #37 design plan).
//
// Why the refactor: Issue #37 needs the popover to open itself when a
// Zoom or Teams call is detected. There is no supported way to open
// a `MenuBarExtra` popover from code on macOS 14, so the menu-bar
// surface is hosted through AppKit for the one capability that
// matters here. SwiftUI content stays untouched.

import AppKit
import SwiftUI
import os.log

private let statusItemLogger = Logger(
    subsystem: "dev.jyst.Jyst",
    category: "StatusItemController"
)

/// Hosts the menu-bar `NSStatusItem` and its `NSPopover`.
/// Created once in `AppDelegate.applicationDidFinishLaunching` and
/// retained for the lifetime of the app.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private let coordinator: RecordingCoordinator
    /// True while `togglePopover()` is driving a programmatic close.
    /// Reset in `popoverDidClose(_:)`. Lets the delegate distinguish
    /// a user-initiated dismissal (click outside, Esc) from a toggle
    /// close so the latter does not get interpreted as **Not now**
    /// (SPEC §10.5).
    private var isProgrammaticallyClosing = false

    init(coordinator: RecordingCoordinator) {
        self.coordinator = coordinator
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        configurePopover()
        configureStatusItem()
    }

    /// Opens the popover under the status button if it is not already
    /// visible. Called from `RecordingCoordinator.onShouldPresentPopover`
    /// on `.idle → .callDetected` so the user does not have to find the
    /// menu-bar item mid-call.
    ///
    /// Elevates the popover's window to `.statusBar` level after
    /// showing — Jyst runs as `.accessory` and macOS 14+ no longer
    /// lets background apps steal activation from the frontmost app
    /// (`NSApplication.activate` is deprecated and does not actually
    /// bring an accessory app forward against user intent). Without
    /// this, the popover opens behind Zoom/Teams in fullscreen and
    /// the user never sees it; `.statusBar` level floats it over
    /// everything.
    func showPopover() {
        guard let button = statusItem.button else {
            statusItemLogger.error("showPopover: no status button")
            return
        }
        guard !popover.isShown else {
            statusItemLogger.debug("showPopover: already shown")
            return
        }
        statusItemLogger.debug("showPopover: opening popover")
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if let window = popover.contentViewController?.view.window {
            window.level = .statusBar
        } else {
            statusItemLogger.error("showPopover: no popover window after show")
        }
    }

    // MARK: - NSPopoverDelegate

    /// NSPopoverDelegate callback that fires on every close.
    /// `isProgrammaticallyClosing` is set by `togglePopover` when the
    /// close comes from the status-item toggle; anything else — click
    /// outside the popover, Esc, space/display switch — is treated
    /// as a user dismissal. `popoverDidDisappear` on the SwiftUI side
    /// still runs on every close and handles the `.nothingRecorded`
    /// one-shot flag independently.
    func popoverDidClose(_ notification: Notification) {
        let wasProgrammatic = isProgrammaticallyClosing
        isProgrammaticallyClosing = false
        if !wasProgrammatic {
            coordinator.popoverWasDismissedByUser()
        }
    }

    // MARK: - Private

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = NSHostingController(
            rootView: MenuBarContent().environment(coordinator)
        )
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(togglePopover)

        // Clear the default NSStatusItem image/title so the hosted
        // SwiftUI label is the only thing laying out the button
        // width. Without this, `.variableLength` sizes to the sum of
        // the native title bounds and the SwiftUI HStack, which
        // produces visible jitter as the elapsed clock ticks during
        // `.recording`.
        button.image = nil
        button.title = ""
        button.imagePosition = .noImage

        // The tray label is SwiftUI (same shape MenuBarExtra used): an
        // SF Symbol in the resting state, `[icon] ● MM:SS` while
        // recording. Hosted as a subview so state changes re-render in
        // place; NSHostingView propagates its intrinsic size up, which
        // combines with `variableLength` to auto-resize the button.
        let hosting = NSHostingView(rootView: TrayLabel().environment(coordinator))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.setContentHuggingPriority(.required, for: .horizontal)
        button.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            hosting.centerYAnchor.constraint(equalTo: button.centerYAnchor),
        ])
    }

    @objc private func togglePopover() {
        if popover.isShown {
            isProgrammaticallyClosing = true
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }
}

/// SwiftUI view that renders the tray label. SPEC §10.4: not recording
/// = icon only; recording = `[mark] ● MM:SS`. Reads the coordinator
/// from the environment so state changes re-render in place.
struct TrayLabel: View {
    @Environment(RecordingCoordinator.self) private var coordinator

    var body: some View {
        switch coordinator.state {
        case .recording(_, let elapsed, _):
            HStack(spacing: 4) {
                Image(systemName: "waveform.circle")
                Image(systemName: "circle.fill")
                    .foregroundStyle(.red)
                Text(formatElapsed(elapsed))
                    .monospacedDigit()
            }
            .padding(.horizontal, 6)
        default:
            Image(systemName: "waveform.circle")
                .padding(.horizontal, 6)
        }
    }
}
