// JystApp — SwiftUI entry point for the Jyst menu bar app.
//
// This target is intentionally thin: it owns the menu-bar surface and
// delegates everything else to JystCore and JystAudio.
//
// The menu bar surface is hosted through AppKit (`StatusItemController`
// → `NSStatusItem` + `NSPopover`) rather than SwiftUI's `MenuBarExtra`.
// SwiftUI's scene has no programmatic open on macOS 14, which blocks
// the "auto-open when a Zoom/Teams call is detected" behavior from
// SPEC §10.5 and Issue #37. The popover content and the tray label
// is still pure SwiftUI — see `MenuBarContent.swift`. The tray label
// in `StatusItemController.swift`.
//
// The Getting Started window (SPEC §10.10) is hosted via AppKit in
// `AppDelegate` — SwiftUI's `Window` scene does not auto-open at
// launch on macOS 14 the way we need it to, so an explicit NSWindow
// gives us a predictable lifecycle. See `OnboardingWindow.swift`.

import AppKit
import JystAppCore
import SwiftUI

@main
struct JystApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// SwiftUI's `Settings` scene gives us the Jyst Settings window,
    /// the `Cmd+,` shortcut, and dark/light theming for free. The
    /// real menu-bar surface is still the AppKit `StatusItemController`
    /// set up in `AppDelegate`.
    var body: some Scene {
        Settings {
            SettingsView(settings: appDelegate.settings)
                .environment(appDelegate.coordinator)
        }
    }
}

/// Hosts the Getting Started window when the app launches for the
/// first time. The flag lives in `UserDefaults`
/// (`OnboardingCoordinator.onboardingCompletedKey`) and is written by
/// the window's Done button. Developers can re-trigger the window by
/// running `defaults delete dev.jyst.Jyst onboardingCompleted` before
/// relaunching — see `CONTRIBUTING.md`.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let settings = SettingsStore()
    lazy var coordinator = RecordingCoordinator(settings: settings)
    private var statusItemController: StatusItemController?
    private var onboardingWindow: NSWindow?
    private var onboardingCoordinator: OnboardingCoordinator?
    private var activationTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The Jyst mark becomes the Dock icon during any `.regular`
        // activation (e.g. while the Getting Started window is up).
        // Without this the Dock would show a generic white square
        // because the bundle ships no AppIcon.appiconset. A proper
        // multi-size AppIcon arrives with the release-signing PR.
        NSApplication.shared.applicationIconImage = Self.drawJystMark(size: 512)

        let controller = StatusItemController(coordinator: coordinator)
        statusItemController = controller
        // Accessing `coordinator` above triggers its `lazy` init here,
        // which starts the call-activity monitor. If the monitor
        // yields `.active` between its first `for await` iteration
        // and the wiring of `onShouldPresentPopover` below, the
        // open signal is buffered via `pendingPopoverOpen` and
        // replayed by the property's `didSet`. See the
        // `onShouldPresentPopover` docstring for why.
        coordinator.onShouldPresentPopover = { [weak controller] in
            controller?.showPopover()
        }
        coordinator.onShouldDismissPopover = { [weak controller] in
            controller?.closePopover()
        }

        let completed =
            UserDefaults.standard.bool(forKey: OnboardingCoordinator.onboardingCompletedKey)
        if !completed { showOnboarding() }
    }

    /// Core Graphics rendering of the two-bar Jyst mark (apricot /
    /// aqua), matching the SwiftUI `JystMark` shape used elsewhere.
    /// Uses `NSImage(size:flipped:drawingHandler:)` so AppKit
    /// rasterizes at the device scale on demand — a single
    /// `lockFocus()` raster at 512 pt would blur on a Studio Display
    /// at @2x or in large Finder/Spotlight thumbnails. The drawing
    /// handler expresses all dimensions as fractions of the handed-in
    /// rect so the same code renders crisp at any requested size.
    private static func drawJystMark(size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            // Mark takes 78% of the canvas width, two bars of 23%
            // height each with a 9% gap between them. Corner radius
            // matches the SwiftUI 2.5pt-of-7pt-height proportion.
            let markWidth = rect.width * 0.78
            let barHeight = rect.height * 0.23
            let gap = rect.height * 0.09
            let originX = rect.minX + (rect.width - markWidth) / 2
            let centerY = rect.midY
            let topBarY = centerY + gap / 2
            let bottomBarY = centerY - gap / 2 - barHeight
            let corner = barHeight * (2.5 / 7)

            NSColor(red: 232 / 255, green: 160 / 255, blue: 138 / 255, alpha: 1).setFill()
            NSBezierPath(
                roundedRect: NSRect(x: originX, y: topBarY, width: markWidth, height: barHeight),
                xRadius: corner, yRadius: corner
            ).fill()

            NSColor(red: 112 / 255, green: 199 / 255, blue: 199 / 255, alpha: 1).setFill()
            NSBezierPath(
                roundedRect: NSRect(
                    x: originX, y: bottomBarY, width: markWidth, height: barHeight),
                xRadius: corner, yRadius: corner
            ).fill()

            return true
        }
    }

    private func showOnboarding() {
        let coordinator = OnboardingCoordinator()
        onboardingCoordinator = coordinator

        let root = OnboardingWindow(onDone: { [weak self] in
            self?.onboardingWindow?.close()
        })
        .environment(coordinator)

        let hosting = NSHostingController(rootView: root)
        hosting.sizingOptions = .preferredContentSize

        let window = NSWindow(contentViewController: hosting)
        window.title = "Getting started"
        window.styleMask = [.titled, .closable]
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.center()

        // Jyst runs as `.accessory` (menu-bar-only, LSUIElement=YES)
        // which hides it from the Dock and Cmd+Tab. That is correct
        // for the steady state but wrong for onboarding: after the
        // TCC prompt closes, macOS returns focus to whichever app
        // was active before, and the Getting Started window slips
        // behind everything with no way back. Flip to `.regular`
        // while the window is on screen — the Dock briefly shows a
        // Jyst icon, Cmd+Tab works, and focus returns here after
        // every system prompt. `windowWillClose` flips it back.
        NSApplication.shared.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
        onboardingWindow = window

        // SPEC §10.10: "The row updates by itself when they return"
        // from System Settings. Refresh on every app activation so a
        // permission granted while Jyst was in the background surfaces
        // immediately — `.onAppear` alone would fire only on the first
        // window presentation.
        activationTask = Task { @MainActor [weak self] in
            for await _ in NotificationCenter.default.notifications(
                named: NSApplication.didBecomeActiveNotification)
            {
                self?.onboardingCoordinator?.refresh()
            }
        }
    }

    /// NSWindowDelegate callback that fires for both programmatic
    /// `close()` (Done path) and the red-button close. Single tear-
    /// down site so onboarding state is always consistent.
    func windowWillClose(_ notification: Notification) {
        activationTask?.cancel()
        activationTask = nil
        onboardingCoordinator = nil
        onboardingWindow?.delegate = nil
        onboardingWindow = nil
        NSApplication.shared.setActivationPolicy(.accessory)
        // TODO: SPEC §10.10 — after Done the popover should open
        // once so the user sees where Jyst lives. Infrastructure is
        // now in place (`statusItemController?.showPopover()`); a
        // follow-up PR will wire it from a Done-specific callback on
        // `OnboardingCoordinator`, distinguishing it from a red-button
        // close so the popover does not open after a cancel.
    }
}
