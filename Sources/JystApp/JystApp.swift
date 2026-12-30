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
// The Getting Started and Settings windows are both hosted via AppKit
// in `AppDelegate` as plain `NSWindow`s. SwiftUI's `Settings { }` scene
// installs its `showSettingsWindow:` handler through the standard main
// menu, which Jyst — running as `.accessory` with LSUIElement = YES —
// does not load, so the selector-based open silently no-ops. Hosting
// the window ourselves also side-steps the activation-policy flip the
// `Settings` scene would need to take focus. See `OnboardingWindow.swift`
// and `SettingsView.swift`.

import AppKit
import JystAppCore
import JystTranscription
import SwiftUI

@main
struct JystApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// `App.body` requires at least one `Scene`; an empty `Settings`
    /// scene is the smallest no-op. Jyst's actual Settings window is
    /// an AppKit `NSWindow` opened by `AppDelegate.showSettingsWindow()`
    /// — see the top-of-file comment and `AppDelegate` for why.
    ///
    /// The `.commands` modifier replaces the auto-wired `.appSettings`
    /// command group so `Cmd+,` routes to the AppKit window instead of
    /// opening the empty SwiftUI `Settings` scene, which would show as
    /// a tiny titleless window on top of ours.
    var body: some Scene {
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("Jyst Settings…") {
                        appDelegate.showSettingsWindow()
                    }
                    .keyboardShortcut(",", modifiers: .command)
                }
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
    private var settingsWindow: NSWindow?
    private var activationTask: Task<Void, Never>?
    private var isQuitDialogOpen = false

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
        coordinator.onShouldPresentSettingsWindow = { [weak self] in
            self?.showSettingsWindow()
        }
        coordinator.onShouldQuit = {
            NSApplication.shared.terminate(nil)
        }

        let completed =
            UserDefaults.standard.bool(forKey: OnboardingCoordinator.onboardingCompletedKey)
        if !completed { showOnboarding() }
    }

    // MARK: - Quitting (SPEC §10.6)

    /// Every way of quitting lands here: the popover row, Cmd+Q, the
    /// Dock, AppleScript, and log out, restart, or shut down.
    func applicationShouldTerminate(
        _ sender: NSApplication
    ) -> NSApplication.TerminateReply {
        var isRecording = false
        if case .recording = coordinator.state { isRecording = true }

        switch QuitFlow.decide(
            isRecording: isRecording,
            isSystemQuit: Self.isSystemQuit,
            isDialogOpen: isQuitDialogOpen
        ) {
        case .quitNow:
            return .terminateNow
        case .ignore:
            return .terminateCancel
        case .ask:
            // AppKit drops any quit that arrives while this method is
            // still running, so a dialog opened from here would hold up
            // a log out. Cancel this quit and ask right after instead.
            // `RunLoop.perform` rather than a Task: a modal loop inside
            // a main-queue block would freeze the main actor.
            isQuitDialogOpen = true
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated { self?.askBeforeQuitting() }
            }
            return .terminateCancel
        }
    }

    private func askBeforeQuitting() {
        guard case .recording(_, let elapsed, let bundleIdentifier) = coordinator.state else {
            // The recording ended in between, so nothing is left to ask.
            isQuitDialogOpen = false
            NSApp.terminate(nil)
            return
        }

        // The popover floats at status-bar level and swallows Esc.
        statusItemController?.closePopover()

        let alert = NSAlert()
        alert.messageText = QuitFlow.dialogTitle
        alert.informativeText = QuitFlow.dialogText(
            elapsed: elapsed,
            bundleIdentifier: bundleIdentifier,
            isModelDownloaded: SpeechModel.isDownloaded() && DiarizationModel.isDownloaded()
        )
        alert.addButton(withTitle: "Transcribe and quit")
        alert.addButton(withTitle: "Quit without transcribing")
        alert.addButton(withTitle: "Keep recording").keyEquivalent = "\u{1b}"
        // Modal windows block termination by default, which would also
        // hold up a log out that starts while this is open.
        alert.window.preventsApplicationTerminationWhenModal = false

        coordinator.quitDialogWillOpen()
        // Same accessory-app workaround as `showSettingsWindow()`.
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        isQuitDialogOpen = false
        coordinator.quitDialogDidClose()

        switch response {
        case .alertFirstButtonReturn:
            coordinator.transcribeThenQuit()
            statusItemController?.showPopover()
        case .alertSecondButtonReturn:
            if coordinator.discardRecordingInProgress() {
                NSApp.terminate(nil)
            } else {
                statusItemController?.showPopover()
            }
        default:
            break
        }
    }

    /// True when macOS is logging out, restarting, or shutting down.
    /// Only those quit events carry a reason; Cmd+Q, the Dock, and
    /// AppleScript send none.
    private static var isSystemQuit: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
            event.eventID == AEEventID(kAEQuitApplication)
        else { return false }
        let reason = AEKeyword(kAEQuitReason)
        return event.attributeDescriptor(forKeyword: reason) != nil
            || event.paramDescriptor(forKeyword: reason) != nil
    }

    /// Opens the Settings window, or brings the existing one to the
    /// front if already shown. The window is a plain `NSWindow` hosting
    /// `SettingsView` — see the top-of-file comment for why we do not
    /// use SwiftUI's `Settings { }` scene. Stays in `.accessory`
    /// activation policy (no Dock flash, no Cmd-Tab entry); an
    /// `.accessory` app can still host a key window that takes focus.
    ///
    /// Uses `activate(ignoringOtherApps: true)` rather than the newer
    /// cooperative `activate()` because Jyst is almost always triggered
    /// from the menu bar while a different app is frontmost, and
    /// cooperative activation can leave our window behind that app's
    /// windows. The deprecation is accepted here — Apple's own
    /// documentation lists this as the accessory-app workaround.
    func showSettingsWindow() {
        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let root = SettingsView(settings: settings)
            .environment(coordinator)

        let hosting = NSHostingController(rootView: root)
        hosting.sizingOptions = .preferredContentSize

        let window = EscapeClosableWindow(contentViewController: hosting)
        window.title = "Jyst Settings"
        window.styleMask = [.titled, .closable]
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.center()
        // Restore user-chosen position across launches. Call after
        // `center()` so the first-ever open is centered; subsequent
        // opens pick up the saved frame from `NSWindow Frame …`
        // defaults and override the centered placement.
        window.setFrameAutosaveName("dev.jyst.Jyst.Settings")

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow = window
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
    /// `close()` (Done path) and the red-button close. Routes to the
    /// right tear-down path by window identity so onboarding and
    /// Settings state stay consistent.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }

        // Null the delegate on the local `window` (not the stored
        // property) so a future change that reassigns the stored
        // reference between willClose and this teardown still cleans
        // up the right window.
        window.delegate = nil

        if window === onboardingWindow {
            activationTask?.cancel()
            activationTask = nil
            onboardingCoordinator = nil
            onboardingWindow = nil
            // Only flip back to `.accessory` if no other owned window
            // is still on screen. The Settings window can be opened
            // while onboarding is up; if we unconditionally demote
            // the activation policy, Settings loses focus and drops
            // behind other apps.
            if settingsWindow?.isVisible != true {
                NSApplication.shared.setActivationPolicy(.accessory)
            }
            // TODO: SPEC §10.10 — after Done the popover should open
            // once so the user sees where Jyst lives. Infrastructure is
            // now in place (`statusItemController?.showPopover()`); a
            // follow-up PR will wire it from a Done-specific callback on
            // `OnboardingCoordinator`, distinguishing it from a red-button
            // close so the popover does not open after a cancel.
        } else if window === settingsWindow {
            settingsWindow = nil
        }
    }
}

/// `NSWindow` subclass whose `cancelOperation(_:)` closes the window.
/// `NSResponder` forwards the Esc key to `cancelOperation(_:)` when no
/// other responder consumes it, which gives the Settings window the
/// standard macOS "Esc closes the sheet/panel" behaviour. The red
/// close-box still works through the inherited `performClose(_:)`.
final class EscapeClosableWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }
}
