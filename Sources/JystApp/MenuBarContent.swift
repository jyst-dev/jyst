// SwiftUI view rendered inside the menu-bar popover.
//
// v0.1.0 PR 1 ships only the Idle state from SPEC §10.5. The real
// state machine (Call detected, Recording, Transcribing, Note saved,
// Nothing recorded, Speech model needed, Setup unfinished) arrives in
// later PRs along with JystCore's session orchestration.
//
// Copy locked by SPEC §10.5 "Ready to record" row. The bottom "Quit
// Jyst" item matches SPEC §10.5 "Always at the bottom"; Copy consent
// notice and Settings… land with their respective PRs.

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

            Divider()

            Button("Quit Jyst") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(width: 280, alignment: .leading)
    }
}

#Preview {
    MenuBarContent()
}
