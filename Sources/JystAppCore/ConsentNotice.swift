// SPEC §10.2 consent-notice copy. The exact string is verbatim-locked
// by the SPEC; the project CLAUDE.md flags it as one of two copy
// locks that may never be paraphrased.
//
// Referenced by both the menu-bar popover's "Copy consent notice"
// row and the Settings window's Permissions section (SPEC §10.9),
// so it lives in a module both can see without either reaching into
// the other.

public enum ConsentNotice {
    public static let text: String =
        "Hi — I'm recording this meeting with Jyst (jyst.dev) so we can share"
        + " accurate notes. The audio stays on my Mac. Please let me know"
        + " if you'd prefer I don't record."
}
