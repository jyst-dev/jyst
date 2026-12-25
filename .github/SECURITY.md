# Security Policy

Please **do not open public GitHub issues** for security vulnerabilities in Jyst.

Report them privately to **`hello@jyst.dev`**. We acknowledge reports within a few business days and coordinate a fix timeline before public disclosure.

## Scope
Jyst is a local-first macOS application. We are particularly interested in reports covering:
- Audio-capture permission or data-leak issues (Core Audio Taps, `AVAudioEngine`, TCC)
- Local storage of transcripts, audio spool files, or future Keychain-stored credentials
- Any path by which raw audio could leave the Mac without explicit user action

## Supported Versions
Only the latest released version of Jyst receives security fixes. Pre-`v1.0.0` versions may require upgrading to the newest `v0.x` release to receive patches.
