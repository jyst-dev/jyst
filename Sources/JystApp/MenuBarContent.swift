// SwiftUI view rendered inside the menu-bar popover.
//
// v0.1.0 PR 1 ships the SPEC §10.5 Idle state: the "Ready to record"
// header row with its primary **Start recording** action, and the
// "Always at the bottom" strip (Copy consent notice, Settings… ⌘,,
// Quit Jyst ⌘Q). Everything but Quit is a disabled stub so the layout
// matches §10.5 from day one; the actions land with later PRs:
//   - Start recording      → wires JystCore session start (PR 2).
//   - Copy consent notice  → writes the SPEC §10.2 string to the
//                            pasteboard (PR 2 or when Settings lands).
//   - Settings…            → opens the Settings window (SPEC §10.9).
// Other popover states (Call detected, Recording, Transcribing,
// Note saved, Nothing recorded, Speech model needed, Setup unfinished)
// arrive with the PRs that need them.

import SwiftUI

struct MenuBarContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Ready to record")
                    .font(.headline)
                Text("Jyst will ask when a Zoom or Teams call starts.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // TODO(PR 2): wire to JystCore recording start.
            Button("Start recording") {
            }
            .buttonStyle(.borderedProminent)
            .disabled(true)
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                // TODO(later PR): copy the SPEC §10.2 string to NSPasteboard.
                Button("Copy consent notice") {
                }
                .disabled(true)
                .frame(maxWidth: .infinity, alignment: .leading)

                // TODO(later PR): open the Settings window (SPEC §10.9).
                Button("Settings…") {
                }
                .keyboardShortcut(",")
                .disabled(true)
                .frame(maxWidth: .infinity, alignment: .leading)

                Button("Quit Jyst") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q")
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .frame(width: 280, alignment: .leading)
    }
}

#Preview {
    MenuBarContent()
}
