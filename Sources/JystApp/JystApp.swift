// JystApp — SwiftUI entry point for the Jyst menu bar app.
//
// This target is intentionally thin: it owns the menu-bar surface and
// delegates everything else to JystCore and JystAudio. v0.1.0 PR 1
// scaffolds the tray, popover shell, and Quit action. Audio capture
// (Lane A) arrives in PR 2; transcription in PR 3.
//
// `MenuBarExtra` + `.menuBarExtraStyle(.window)` is the SwiftUI-native
// replacement for an `NSStatusItem` + `NSHostingView` pair. It gives us
// the popover surface SPEC §10.5 calls for, keeps the view tree pure
// SwiftUI, and tracks the system light/dark/motion settings for free.

import SwiftUI

@main
struct JystApp: App {
    var body: some Scene {
        // Placeholder SF Symbol until the branded two-bar mark lands
        // (SPEC §10.4, docs/design/jyst-mark.svg). The mark goes in with
        // the release-prep PR along with the app icon (SPEC §13).
        MenuBarExtra("Jyst", systemImage: "waveform.circle") {
            MenuBarContent()
        }
        .menuBarExtraStyle(.window)
    }
}
