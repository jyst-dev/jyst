// AppKit-backed replacement for SwiftUI's `MenuBarExtra` scene.
// Owns the `NSStatusItem` + `NSPopover` pair that render the menu-bar
// surface. Popover content is still SwiftUI; the tray label itself
// is drawn with plain `NSStatusBarButton` title + image, which is
// what native menu-bar apps do. Previous attempts to host a SwiftUI
// `TrayLabel` in the button never ticked the recording clock —
// `NSHostingView` doesn't reliably propagate `@Observable` updates
// and `NSHostingController` added as a subview had sizing problems
// that left the label invisible. Native AppKit sidesteps both.
//
// Why the refactor in the first place: Issue #37 needs the popover to
// open itself when a Zoom or Teams call is detected. There is no
// supported way to open a `MenuBarExtra` popover from code on macOS
// 14, so the menu-bar surface is hosted through AppKit for the one
// capability that matters here.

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
    /// Global event monitor used while the popover is shown. Fires on
    /// mouse-down events outside the app (status bar, Dock, other
    /// windows, the desktop) and closes the popover, except while the
    /// Call detected prompt is up. See
    /// `installClickMonitor()` for why this replaces the built-in
    /// `.transient` behavior.
    private var outsideClickMonitor: Any?
    /// Local keyDown monitor used while the popover is shown. Fires
    /// on Esc (keyCode 53) and closes the popover. Needed because
    /// `.applicationDefined` disables AppKit's built-in Esc-to-close
    /// that `.transient` would have given us. A local monitor only
    /// sees keys sent to Jyst, and an auto-opened prompt does not take
    /// keyboard focus from the call app, so there Esc works only after
    /// the user clicks into the popover (SPEC §10.5).
    private var escapeKeyMonitor: Any?

    init(coordinator: RecordingCoordinator) {
        self.coordinator = coordinator
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        configurePopover()
        configureStatusItem()
        updateTrayLabel()
        armTrayLabelUpdates()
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
            // The Call detected prompt stays open while the user moves
            // around (SPEC §10.5), so it has to follow them to another
            // Space or a fullscreen call. Left behind, its countdown
            // would dismiss the call unseen.
            window.collectionBehavior.formUnion([.canJoinAllSpaces, .fullScreenAuxiliary])
        } else {
            statusItemLogger.error("showPopover: no popover window after show")
        }
        installClickMonitor()
        installEscapeKeyMonitor()
    }

    /// Closes the popover programmatically. No-op if not shown. Used
    /// on Start recording, when the Call detected prompt goes away
    /// (Not now, countdown expiry, call ended), and by the "Settings…"
    /// row: the Settings window takes focus but the popover's
    /// `.applicationDefined` behaviour doesn't dismiss it on another
    /// window activation, so we close it explicitly.
    func closePopover() {
        guard popover.isShown else { return }
        popover.performClose(nil)
    }

    // MARK: - NSPopoverDelegate

    /// Fires every time the popover appears. Routes to
    /// `coordinator.popoverDidAppear()` which owns the full on-appear
    /// state machine: visibility flag, `.callDetected` countdown
    /// start, `.permissionDenied` settle-back, `.nothingRecorded`
    /// one-shot flag.
    func popoverDidShow(_ notification: Notification) {
        coordinator.popoverDidAppear()
    }

    /// Fires on every popover close — user click-away, Esc, and
    /// programmatic `performClose`. SPEC §10.5 (Issue #39): closing
    /// never dismisses the detected call; the coordinator just
    /// cancels its countdown so a background popover can't silently
    /// time out, and clears the `.nothingRecorded` one-shot flag.
    func popoverDidClose(_ notification: Notification) {
        removeClickMonitor()
        removeEscapeKeyMonitor()
        coordinator.popoverDidDisappear()
    }

    // MARK: - Private

    private func configurePopover() {
        // `.applicationDefined` means AppKit does NOT auto-close on
        // click-out. We handle close manually via a global event
        // monitor installed in `showPopover()`. This fixes two issues
        // that `.transient` had:
        //   1. Clicking the status item while the popover was open
        //      raced between transient-close (dismissing the popover)
        //      and the button action (which re-opened it), so
        //      clicking the top of the icon kept re-opening instead
        //      of toggling cleanly.
        //   2. Clicks on empty menu-bar area did not reliably close
        //      the popover under `.transient`; NSMenu-based apps
        //      (Zoom etc.) always close on any outside click, and we
        //      want the same.
        popover.behavior = .applicationDefined
        // Native NSMenu has no open/close animation; Zoom and other
        // menu-bar apps feel instant because they use NSMenu. With
        // `animates = true` the popover's fade/scale adds ~150-200 ms
        // of perceived latency on every open. `false` lands it in a
        // single frame — closer to the native feel.
        popover.animates = false
        popover.delegate = self
        popover.contentViewController = NSHostingController(
            rootView: MenuBarContent().environment(coordinator)
        )
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(togglePopover)
    }

    @objc private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    // MARK: - Tray label (native)

    /// Re-renders the status-bar button whenever the coordinator's
    /// observed state changes. One tick of `withObservationTracking`
    /// fires once per state mutation; we re-arm after each fire so
    /// the recording clock's 500 ms re-assignments all propagate.
    /// Scheduling the re-render on a Task hop (rather than inline
    /// inside `onChange`) avoids re-entering the observation system
    /// mid-fire.
    private func armTrayLabelUpdates() {
        withObservationTracking {
            _ = coordinator.state
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateTrayLabel()
                self.armTrayLabelUpdates()
            }
        }
    }

    /// Writes the current state as plain `NSStatusBarButton` title +
    /// image. Native NSStatusBar does the layout and width changes
    /// automatically with `NSStatusItem.variableLength`, so the item
    /// grows to accommodate the elapsed-time text when recording and
    /// shrinks back when idle. This is the same path Zoom, Slack and
    /// macOS's own system items use.
    private func updateTrayLabel() {
        guard let button = statusItem.button else { return }
        let waveform = NSImage(
            systemSymbolName: "waveform.circle",
            accessibilityDescription: "Jyst"
        )
        switch coordinator.state {
        case .recording(_, let elapsed, _):
            // SPEC §10.4: `[mark] ● MM:SS`. The red dot is a Unicode
            // bullet character coloured via an attributed title;
            // using a glyph (vs a separate NSImage) keeps the layout
            // single-run and avoids the status button's inherent
            // image-text spacing from drifting the dot away from
            // the elapsed-time run.
            button.image = waveform
            button.imagePosition = .imageLeading
            let elapsedText = formatElapsed(elapsed)
            let attributed = NSMutableAttributedString(
                string: " ● " + elapsedText,
                attributes: [
                    .font: NSFont.menuBarFont(ofSize: 0).monospacedDigitFont
                ]
            )
            if let dotRange = attributed.string.range(of: "●") {
                let nsRange = NSRange(dotRange, in: attributed.string)
                attributed.addAttribute(
                    .foregroundColor,
                    value: NSColor.systemRed,
                    range: nsRange
                )
            }
            button.attributedTitle = attributed
        default:
            button.image = waveform
            button.imagePosition = .imageOnly
            button.title = ""
            button.attributedTitle = NSAttributedString()
        }
    }

    // MARK: - Outside-click monitor

    /// Installs a global mouse-down monitor so clicks anywhere
    /// outside Jyst dismiss the popover. `addGlobalMonitorForEvents`
    /// does not fire for events inside the current app, so clicks
    /// on the status button (handled by `togglePopover`) and clicks
    /// inside the popover (handled by `MenuRow` buttons) stay
    /// unaffected. Removed in `popoverDidClose`.
    ///
    /// The Call detected prompt ignores outside clicks (SPEC §10.5):
    /// people click around while joining a call and would lose the
    /// prompt before reading it. The state is checked per click, not
    /// at install time, because the popover can enter or leave the
    /// prompt while it is already open.
    private func installClickMonitor() {
        removeClickMonitor()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .callDetected = self.coordinator.state { return }
                if self.popover.isShown {
                    self.popover.performClose(nil)
                }
            }
        }
    }

    private func removeClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    /// Installs a local keyDown monitor so Esc dismisses the popover
    /// while it is shown. Local monitors see events that the app
    /// would otherwise handle; returning `nil` from the handler
    /// swallows the event so SwiftUI/other responders don't also
    /// react to it. Keycode 53 is Esc.
    private func installEscapeKeyMonitor() {
        removeEscapeKeyMonitor()
        escapeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) {
            [weak self] event in
            guard let self, event.keyCode == 53 else { return event }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.popover.isShown {
                    self.popover.performClose(nil)
                }
            }
            return nil
        }
    }

    private func removeEscapeKeyMonitor() {
        if let monitor = escapeKeyMonitor {
            NSEvent.removeMonitor(monitor)
            escapeKeyMonitor = nil
        }
    }
}

extension NSFont {
    /// Returns a version of `self` whose digits are monospaced.
    /// Keeps all the base font's other attributes (weight, size,
    /// system traits) so the menu-bar label still matches the rest
    /// of the status bar visually, with just the digits locked to
    /// equal advance.
    fileprivate var monospacedDigitFont: NSFont {
        let descriptor = fontDescriptor.addingAttributes([
            .featureSettings: [
                [
                    NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                    NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
                ]
            ]
        ])
        return NSFont(descriptor: descriptor, size: pointSize) ?? self
    }
}
