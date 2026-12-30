# AGENTS.md — Jyst (`jyst.dev`)

## Project Identity
- **Product Name:** Jyst (lowercase: `jyst`)
- **GitHub Org & Repo:** `jyst-dev/jyst`
- **Website:** `https://jyst.dev`
- **Bundle Identifier:** `dev.jyst.Jyst`
- **Target Platform:** macOS 14.2+, Apple Silicon only
- **Tech Stack:** Native Swift 6 + SwiftUI. No Electron. No Python runtime. Target app size ~20 MB (excluding downloaded speech models).
- **Source of Truth:** `docs/SPEC.md` holds locked v0.1.0 decisions. Its §2.1 assigns every feature to v0.1.0, v0.2.0, v0.3.0, the unscheduled signed release, or *Not planned*. Later versions are intentionally out of v0.1.0 scope — the product vision retains them.

## Core Product Philosophy & UX Guardrails
1. **Weightless menu bar app.** Lives quietly in the macOS menu bar. Aesthetic reference: Raycast, Shottr, CleanShot X.
2. **Progressive disclosure.** Zero-config onboarding. Works out of the box without forcing users to install external servers or edit Xcode schemes.
3. **No bots, no chat spam.** Captures system audio + mic locally via Core Audio Taps. Never joins meetings as a bot. Never auto-posts into meeting chats.
4. **Cover one use case, be great at it.** v0.1.0 does one thing: click record on a native Zoom or Teams call → get a clean, speaker-labeled Markdown transcript saved locally. Resist scope creep aggressively.
5. **Friendly and positive tone.** All UI copy is calm, tactile, and non-aggressive. Avoid words like *Kill, Cut, Stop-clutter, Overhear*.

## Locked v0.1.0 Decisions
- **Transcription:** Parakeet TDT 0.6B v3 (~630 MB) via FluidAudio (CoreML/ANE). Single engine. Auto-detect language with English fallback. Model is not bundled and downloads only when the user asks, during first run or later; recordings wait for it. WhisperKit deferred to v0.3.0.
- **Diarization:** Sortformer via FluidAudio (overlap-aware) on Lane B only. Lane A is always `You`. Lane B labels `Speaker 1..N`. No known-speaker suggestions, no voice embeddings in v0.1.0.
- **Summarization:** Deferred to v0.3.0. v0.1.0 writes transcript-only Markdown notes. No LLM integration, no Keychain-stored provider keys, no cloud summarization UX.
- **Recording start:** Prompt on supported call detection. Manual start always available. Off-by-default global *Start recording automatically when a call is detected* toggle; still shows notification + indicator when enabled.
- **Tier-1 apps:** Native Zoom + native Microsoft Teams only. Browser calls deferred to v0.2.0, all other apps to v0.3.0.
- **Dual auto-stop:** call process/assertion end + silence timeout (60 s default, configurable).
- **Echo handling:** the other side's voice leaking from speakers into the mic must not appear as `You`. When unsure, keep the words. Recorded audio is never altered (`docs/SPEC.md` §6.6).
- **Low disk space:** do not start a recording with less than 1 GB available; if space runs out, stop and keep what was captured (`docs/SPEC.md` §6.7).
- **Audio check:** optional **Check audio** button in first run and Settings that confirms sound arrives on both lanes. Keeps nothing (`docs/SPEC.md` §10.11).
- **Empty captures:** discard with “Nothing recorded” notice. No note written.
- **Audio retention:** auto-delete raw audio after 7 days by default (options: Right after transcribing / After 7 days / After 30 days / Never). Audio without a note yet is always kept until transcribed or explicitly discarded. Notes always kept.
- **UI surface:** menu bar popover + Settings, plus a one-time welcome window on first run. No main library window.
- **Visual design:** follow `docs/SPEC.md` §10.4–§10.11 and the reference pictures in `docs/design/`. Static two-bar mark; the menu bar item widens to a red dot + elapsed time while recording. `You` is always apricot, `Others` is always aqua. Red means recording, amber means a warning. Native controls and materials, not a copy of the website's CSS.
- **Quitting:** quitting while recording always asks first: *Transcribe and quit*, *Quit without transcribing* (deletes that recording's audio immediately), or *Keep recording*. Quitting while transcribing, a restart, or a crash never loses audio; transcription resumes on next launch (`docs/SPEC.md` §10.6).
- **Code layout:** SwiftPM package (`JystAudio`, `JystCore`) + thin Xcode `JystApp` target. `Packages/AudioTap/` vendored from pasrom (MIT). CLI (`jyst`) and MCP (`JystMCP`) targets return with v0.3.0.
- **Note format & title:** Flat YAML frontmatter with `format_version: 1`, parser-tolerant of unknown keys, + timestamped speaker-labeled transcript. Filename `<App> - YYYY-MM-DD HH-mm.md` (summary-derived titles return in v0.3.0).
- **MCP:** Deferred to v0.3.0. Will use `modelcontextprotocol/swift-sdk`.
- **Consent UX:** one-time first-run reminder card + persistent **Copy consent notice** button (exact copy in `docs/SPEC.md` §10.2) + visible menu bar recording indicator.
- **Lightweight by default:** anything large is an optional, user-started download with its size shown. Never bundled, never automatic. Release builds fail if `Jyst.app` or the DMG is over 25 MB (`docs/SPEC.md` §4, §13).
- **Releases:** v0.1.0 ships a DMG on GitHub Releases + a cask in Jyst's own Homebrew tap, not notarized, with first-open instructions and no paid Apple membership. Published only after the 20-call quality bar. Developer ID signing, notarization, and Sparkle 2 belong to an unscheduled signed release that starts only when the owner decides (`docs/SPEC.md` §2.1, §13).
- **Swift toolchain:** `swift-tools-version: 6.2`, `swiftLanguageModes: [.v6]`, `.treatAllWarnings(as: .error)` per target, `platforms: [.macOS("14.2")]`. Strict concurrency complete.

## Key Features (v0.1.0 MVP Scope)
1. **Dual-lane audio capture.** Core Audio Taps (`AudioHardwareCreateProcessTap`) for Lane B (system audio = `Others`) + `AVAudioEngine` for Lane A (mic = `You`), kept isolated as separate 16 kHz mono streams — never pre-mixed. Spool raw PCM to disk (`0600`) to avoid RAM bloat (~460 MB/hour hazard if buffered in RAM). AirPods HFP protection (default to built-in mic when Bluetooth output is active; no override UI in v0.1.0). Per-channel TCC health checks with menu bar warnings.
2. **Call detection and dual auto-stop.** Native Zoom + native Teams via macOS power assertions (no Screen Recording, no Accessibility). Prompt to record + off-by-default auto-record toggle. Auto-end when the call process/assertion ends or silence timeout is reached. No-speech captures are discarded with a “Nothing recorded” notice.
3. **On-device transcription and diarization.** Parakeet TDT 0.6B v3 via FluidAudio; language auto-detect with English fallback; independent ASR per lane. Sortformer diarization on Lane B only; labels `Speaker 1..N`. All processing and storage stays local.
4. **Markdown output with custom templates.** Clean `.md` files to `~/Documents/Jyst/` (user-configurable, e.g., Obsidian vault) with YAML frontmatter (`format_version: 1`, `date`, `start`, `duration_minutes`, `app`, `speakers`, `language`), flat-only values, unknown-key tolerance, template variables, collision-safe filenames, and 7-day default audio retention.
5. **Free release.** One local script builds `Jyst.app` and the DMG and runs the size check. Published to GitHub Releases and Jyst's own Homebrew tap. No Developer ID, no notarization.

## Legal & Privacy Defaults
- Subtle consent reminder during first-run onboarding: *“Please ensure you have permission from all participants before recording.”*
- Persistent **Copy consent notice** button (no OAuth, no chat integrations) copies exactly:
  > Hi — I'm recording this meeting with Jyst (jyst.dev) so we can share accurate notes. The audio stays on my Mac. Please let me know if you'd prefer I don't record.
- v0.1.0 outbound network: only the Parakeet model download, started by the user. Nothing else.
- Raw audio never leaves the Mac.

## Copy Policy for Reference Repos
Jyst draws on three MIT-licensed references: `pasrom/meeting-transcriber` (© 2025 pasrom), `r3dbars/transcripted` (© 2026 r3dbars), `rokib16x/listnr` (© 2026 Rokibul Hasan). See `docs/SPEC.md` §14 for the full policy. In short:
- **Lightweight self-contained utilities** (< ~500 LOC, no Jyst-specific coupling, Swift 6-ready, nothing to strip) may be copied verbatim with a per-file attribution header and `THIRD-PARTY-NOTICES.md` entry recording the upstream path and commit SHA.
- **Feature-adjacent or opinionated modules** are inspiration only — write our own implementation, credit in README Acknowledgments.

## Local Context (git-ignored)
- Before proposing architecture or audio/ML implementations, check `.local/research/competitors.md` and `.local/ideas-backlog.md` for reference patterns and private product notes.
- Keep `THIRD-PARTY-NOTICES.md` populated with every direct SwiftPM dependency and every vendored file (upstream path + commit SHA) before public release. Keep the README Acknowledgments section up to date. `LICENSE` (MIT) is present at the repo root.
