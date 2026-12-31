# Jyst — Product & Architecture Specification

> **Status:** v0.1.0 in development. This file is the source of truth for v0.1.0 product and architecture decisions. §2.1 assigns every feature to a version. Features labelled *Deferred* are intentional — the product vision retains them, but they are out of v0.1.0 scope. `AGENTS.md` summarizes guardrails for agents; `.local/research/competitors.md` contains supporting research (git-ignored).

## 1. Branding & Ecosystem
- **Product name:** Jyst (lowercase in prose/CLI: `jyst`)
- **Bundle ID:** `dev.jyst.Jyst`
- **Domain:** `jyst.dev` (email: `hello@jyst.dev`)
- **Homebrew Cask:** `brew install --cask jyst-dev/tap/jyst` (Jyst's own tap)
- **License:** MIT
- **Positioning:** Always reference as `Jyst (jyst.dev)` in launch posts to avoid search collision with JYSK/jyst.ai.

## 2. Locked v0.1.0 Decisions

| Area | Decision |
| --- | --- |
| **One use case** | Click record on a native Zoom or Teams call → get a clean, speaker-labeled Markdown transcript saved locally. Nothing else. |
| Transcription (ASR) | **Parakeet TDT 0.6B v3** (~630 MB) via FluidAudio (CoreML/ANE). Single engine in v0.1.0. Auto-detect language per recording with English fallback. Model weights are not bundled; they download when the user asks, during first run or later (§10.10). |
| Diarization | **Sortformer** via FluidAudio (overlap-aware) on Lane B only. Lane A is always `You`. Lane B speakers are labeled `Speaker 1..N`. No known-speaker suggestions and no voice embeddings in v0.1.0. |
| Summarization | **Deferred to v0.3.0.** v0.1.0 writes transcript-only Markdown notes. No LLM integration, no Keychain-stored provider keys. |
| Raw audio retention | Auto-delete after **7 days** by default. Options: Right after transcribing / After 7 days / After 30 days / Never (defined in §9.5). Markdown notes are never deleted with audio. |
| Recording start trigger | **Prompt to record** when a supported call is detected. Manual start is always available. Settings includes an off-by-default **Start recording automatically when a call is detected** toggle; when enabled, Jyst still shows a notification and the recording indicator. |
| Empty / no-speech captures | If no speech is detected, delete the audio and show a brief **“Nothing recorded”** notice. No note is written. |
| Tier-1 apps (v0.1.0) | **Native Zoom and native Microsoft Teams only.** Browser calls (Google Meet, browser Zoom/Teams) are **deferred to v0.2.0**, other apps to **v0.3.0**. |
| App UI surface | **Menu bar popover + Settings,** plus a one-time welcome window on first run (§10.10). No main library window in v0.1.0; notes are browsed in Finder/Obsidian. Settings covers: microphone, automatic recording, silence timeout, notes folder, audio retention, speech model (status and download), permissions, and the consent notice (§10.9). |
| Visual design | Two-bar mark in the menu bar; the item **widens to show a red dot and elapsed time while recording**. Lane colors: apricot for `You`, aqua for `Others`. Full design in §10.4–§10.10. |
| Code layout | SwiftPM package (`JystAudio`, `JystCore`) + thin Xcode app target (`JystApp`). `Packages/AudioTap/` is a path-local SwiftPM subpackage vendored from `pasrom/meeting-transcriber` (MIT). CLI (`jyst`) and MCP (`JystMCP`) targets return with v0.3.0. Unit tests run with `swift test`. |
| Markdown format | Flat YAML frontmatter with `format_version: 1`, parser-tolerant of unknown keys, + timestamped speaker-labeled transcript. **Filename:** `<App> - YYYY-MM-DD HH-mm.md`. Summary-derived titles return with summarization in v0.3.0. |
| Silence timeout | **60 seconds** default. Options in Settings: 30 seconds / 60 seconds / 2 minutes / 5 minutes. No free-form value. |
| Consent UX | One-time first-run consent reminder card, persistent **Copy consent notice** button (exact copy in §10.2), clear recording indicator in the menu bar. |
| Releases & distribution | **Free distribution, not notarized.** DMG on GitHub Releases + a Homebrew cask in Jyst's own tap. Users allow the app once in macOS, with clear instructions (§13.1). No paid Apple Developer Program membership. Developer ID signing, notarization, and Sparkle 2 belong to the **signed release** (§2.1, §13.2). |
| Swift toolchain | `swift-tools-version: 6.2`, `swiftLanguageModes: [.v6]`, `.treatAllWarnings(as: .error)` per target, `platforms: [.macOS("14.2")]`. Strict concurrency complete, warnings-as-errors in both manifest and CI. |

### 2.1 Feature Plan by Version

This table decides which version a feature belongs to. A feature moves to an earlier version only with explicit user approval. Later versions are a plan, not a commitment: review them after v0.1.0 has been used on real calls.

| Version | Goal | Features |
| --- | --- | --- |
| **v0.1.0** | Never lose or garble a Zoom or Teams call | Everything locked in §2, including call-end auto-stop (§6.3), recovery after a quit or crash (§10.6), and audio retention (§9.5). Also: echo handling (§6.6), low disk space check (§6.7), audio check (§10.11) |
| **v0.2.0** | More calls, better names | Browser calls (Google Meet, browser Zoom/Teams); naming speakers after a call; custom vocabulary and spelling normalization; run a command when a note is saved |
| **v0.3.0** | Do more with notes | Remembered voices and known-speaker suggestions; summarization and summary-derived titles (§8); CLI and read-only MCP server (§11); WhisperKit multilingual option; other call apps (Slack Huddles, FaceTime, Discord, WhatsApp) |
| **Signed release** (no version yet) | Install without macOS warnings | Developer ID signing and notarization, GitHub Actions release workflow, Sparkle 2 auto-updates (§13.2). Starts only when the owner decides Jyst is good enough, because it needs the paid Apple Developer Program |
| **Not planned** | Keep Jyst small | Dictation, autocomplete, screen capture or screen memory, chat inside the app, cloud sync, team workspaces, bundled AI models, hiding Jyst from screen sharing |

Constraints on later features:
- **Browser calls (v0.2.0)** must be detected without Screen Recording or Accessibility permission. Prove a method in a spike first; if none is reliable, browser calls stay manual-start only.
- **Naming speakers (v0.2.0)** replaces `Speaker N` in the frontmatter and transcript of that note only. Nothing about a voice is stored until remembered voices arrive in v0.3.0, where it is opt-in and stays on the Mac.
- **Run a command (v0.2.0)** is off by default and set by the user. It receives the path of the saved note, never the path of any audio.

## 3. Lessons Learned from Reference Repos

Three MIT-licensed macOS meeting transcribers inform Jyst's architecture (see §14 for attribution and §.local/research/competitors.md for details):

- **Never pre-mix mic and system audio before ASR** (`listnr`, `pasrom`). Mixing causes ASR hallucination on overlapping speech. Lane A (Mic = `You`) and Lane B (System/App = `Others`) stay separate 16 kHz mono streams. Diarize Lane B only.
- **System audio capture via Core Audio Taps, not ScreenCaptureKit** (`pasrom`). `CATapDescription` targets specific meeting app processes without requesting Screen Recording permission.
- **AirPods HFP protection** (`r3dbars`, `pasrom`). When AirPods/Bluetooth headphones are the active output device, default the mic to built-in to avoid SCO/HFP call mode.
- **Per-channel TCC health** (`pasrom`). Permissions can appear granted but deliver digital silence or zero buffers after OS updates. Monitor RMS and buffer delivery per channel; distinguish *denied* from *broken/desynced*.
- **Spill audio to disk** (`listnr` as anti-pattern). In-memory PCM buffering is a ~460 MB/hour hazard. Stream raw PCM to temporary files (`0600` permissions).

## 4. Platform, Permissions & Distribution
- **Target:** macOS 14.2+ (required for Core Audio Taps), Apple Silicon (M1+), native Swift 6 + SwiftUI. No Electron. No Python runtime.
- **Permissions requested:** Microphone (`AVAudioEngine`) and System Audio Recording (Core Audio Taps). **No Screen Recording permission.** No Accessibility permission.
- **Distribution:** Homebrew cask `jyst-dev/tap/jyst` + `.dmg` via GitHub Releases. Not notarized in v0.1.0 (§13.1).
- **Auto-updates:** none in v0.1.0. Users update via `brew upgrade` or by replacing the app. Sparkle 2 comes with the signed release.
- **App size:** target ~20 MB, hard limit 25 MB, excluding the downloaded Parakeet model. Enforced by the release size check (§13).
- **Lightweight by default:** anything large is an optional download that the user starts, with its size shown first. Never bundle it or download it automatically. Jyst stays useful without it, and it can be added later.

## 5. Architecture & Project Layout

```
Package.swift
Sources/
  JystAudio/   # Core Audio Taps (via AudioTap subpackage), AVAudioEngine mic, call detection, silence detector, TCC health
  JystCore/    # Recording session orchestration, storage, Markdown templates
  JystApp/     # SwiftUI menu bar app (thin Xcode target that depends on the SwiftPM package)
Packages/
  AudioTap/    # Vendored from pasrom/meeting-transcriber (MIT, © 2025 pasrom) — path-local SwiftPM subpackage
Tests/
```

CLI (`jyst`) and MCP (`JystMCP`) modules return with v0.3.0 when MCP lands.

## 6. Audio Capture Pipeline

### 6.1 Dual Lanes
- **Lane A (Mic → `You`):** `AVAudioEngine` input, 16 kHz mono.
- **Lane B (System/App → `Others`):** Core Audio Tap (`CATapDescription`) targeting the active call process, 16 kHz mono.
- Run ASR independently per lane; never mix before transcription.
- **Each lane keeps real time.** Both begin when the recording begins, even if the call app plays nothing until later. When a device change or a hold-up interrupts a lane, the missing time is written as silence, so everything after it stays in the right place relative to the other lane.
- Spool raw buffers to local disk files with `0600` permissions during recording; do not hold sessions in RAM.

### 6.2 Call Detection (No Screen Recording Permission)
- **Native Zoom and Microsoft Teams** via macOS power assertions held by the call process (`IOPMCopyAssertionsByProcess`). Reads no window titles.
- Manual start is always available via menu bar/hotkey.
- **Auto-record setting:** off by default. When enabled, Jyst starts immediately on detection but still shows a notification and the recording indicator.
- **Deferred to v0.2.0:** browser calls (Google Meet, browser Zoom/Teams).
- **Deferred to v0.3.0:** Slack Huddles, FaceTime, Discord, WhatsApp, and all other apps.

### 6.3 Dual Auto-Stop
- Stop when the detected call process/assertion ends **or** when Lane A + Lane B remain silent for the configured timeout (60 s default).
- Silence monitoring is per-channel so a stale TCC grant on one lane does not mask an active call on the other.
- On stop, finalize the session and trigger background transcription and diarization.
- **No-speech captures:** after processing, if neither lane yields recognized speech, delete the audio and show a brief “Nothing recorded” notice. No note is written.

### 6.4 TCC Health & Audio Diagnostics
- Monitor buffer delivery and RMS levels per channel independently.
- Surface an amber warning symbol on the affected lane in the popover (§10.5) if one channel drops to zero buffers or digital silence while the other is active. Red is reserved for the recording dot. (The menu bar item's amber symbol per §10.4 is a follow-up PR — see the deferral note below.)
- **Silence thresholds (v0.1.0):** a channel is "silent" when its sliding-window RMS stays below `0.0005` (≈ −66 dBFS) for `30` contiguous seconds. The warning only fires when the *other* channel has had signal within the same 30-second window — "both silent" is a normal meeting pause and never warns. The 30-second debounce is a UX compromise: listener stretches in real meetings run long, the vendored Core Audio Tap watchdog uses `60` s for the same decision.
- Distinguish *denied* from *broken/desynced* permissions in the diagnostics panel. **v0.1.0 limitation:** without a public TCC preflight API we cannot tell these apart at warning time, so the popover lane row uses the §10.9 broken/desynced copy ("No sound arriving" + Open System Settings) as a hedged superset — correct for both causes.
- **Deferred to a follow-up PR:** the menu bar item's amber symbol (§10.4) and the Settings diagnostics panel. v0.1.0 ships the popover lane-row warning only.

### 6.5 AirPods / Bluetooth Protection
- **Trigger (the HFP downgrade):** macOS forces a Bluetooth headset into HFP (hands-free, narrowband) when an app opens its input stream while the *same device* is also acting as the system output. The ground truth is "same CoreAudio device UID on input and output, and the transport is Bluetooth." Don't override when the user has deliberately chosen a USB microphone (e.g. Blue Yeti + AirPods for monitoring); the USB mic is kept.
- **Picker's actual rule (slightly wider):** always swap away from a Bluetooth default input when (a) same-UID input and output, (b) *any* Bluetooth output is active (BT input + different BT output as output), or (c) the system output can't be read at all. The wider rule accepts a benign false positive (BT mic + non-BT output pair — rare; the user loses their preferred mic but keeps full-range audio) to eliminate false negatives (narrowband recording for a whole meeting).
- **When it applies:** at the start of a recording, and again whenever the default input, the default output or the list of devices changes during one. A Bluetooth headset never replaces a working non-Bluetooth microphone during a recording, whichever of the three changed. Any other new default microphone is followed, and a microphone chosen in Settings is kept while it works. The aggregate device Lane B records through is never a candidate. Virtual devices and a nearby iPhone are used only as the default input.
- **Fallback order** when the trigger fires: built-in microphone first (MacBook built-in beats Studio Display's built-in), then USB microphone, then aggregate. A non-Bluetooth input must exist, otherwise we fall through to the next rule.
- **Headless Mac (no built-in):** on a Mac mini / Studio / Pro whose only available input is the paired BT headset, record from that headset rather than block Start. Lane A will be HFP quality. A SPEC §6.4 diagnostic is logged at Start so the user has a record of why audio sounds narrowband; the §10.5 "No sound arriving" amber warning stays reserved for actually silent lanes.
- **Mechanism:** input device is pinned by CoreAudio UID through a raw IO proc on the input device itself (not `AVAudioEngine`, whose input graph silently ignores a post-init device switch).
- **No override UI in v0.1.0.** The sensible default is applied silently. User-facing override returns in a later version if demand materializes.

### 6.6 Echo Handling
- **Problem:** without headphones, the other side's voice leaves the speakers and reaches the microphone. Because the lanes are transcribed separately, the same words can appear twice: under `Speaker N`, and wrongly under `You`.
- **Requirement:** speech that is only leaked call audio must not appear as `You` in the note.
- **When unsure, keep the words.** Losing something the user said is worse than showing a duplicate. Speech by the user while others are talking must survive.
- **Recorded audio is never altered.** Echo handling runs after recording, before the note is written. Lane B may be used as a reference for cleaning Lane A; that is not mixing, and the lanes are still transcribed separately (§6.1).
- **No setting in v0.1.0.** With headphones there is no leak, and the result must be the same as without echo handling.
- **Method:** chosen in a design issue before implementation, by comparing audio echo cancellation with removing duplicated transcript text on the same recordings.

### 6.7 Low Disk Space
- A recording uses about 350 MB per hour across both lanes.
- **Before recording:** if the volume holding the audio folder has less than 1 GB available (about 3 hours), do not start. Show the Not enough space state (§10.5). This applies to automatic recording too.
- **During recording:** if audio can no longer be written, stop, keep everything already on disk, say why, and transcribe what was captured.

## 7. Transcription & Diarization
- **ASR:** Parakeet TDT 0.6B v3 via FluidAudio (CoreML/ANE), ~630 MB download, fast on Apple Silicon. Single engine in v0.1.0.
- **Language:** auto-detect per recording with English fallback when detection is uncertain.
- **Model delivery:** downloaded when the user asks, during first run or later, into `~/Library/Application Support/dev.jyst.Jyst/models/`. Recording works without it; recordings wait and are transcribed once it is ready. The network is used only for the model download in v0.1.0.
- **Diarization:** Sortformer via FluidAudio (overlap-aware) on Lane B only. Lane A is always `You`.
- **Speaker labels:** `Speaker 1..N` with no auto-suggestions. Users may rename a speaker by editing the Markdown file directly (the YAML frontmatter and transcript labels stay in sync by convention, not enforcement).
- **Deferred to v0.2.0:** naming speakers after a call, vocabulary glossary (`vocabulary.json`), post-pass spelling normalization.
- **Deferred to v0.3.0:** WhisperKit multilingual alternative, voice embeddings and known-speaker suggestions.

Speaker labels are applied before assembling the transcript; per-lane timestamps are merged into a single chronological transcript.

## 8. Summarization (Deferred to v0.3.0)

Summarization is not in v0.1.0. v0.1.0 writes transcript-only Markdown notes.

v0.3.0 reintroduces: Ollama / LM Studio local summarization, BYOK cloud providers (OpenAI, Anthropic, OpenRouter) with API keys in macOS Keychain only, first-cloud-send confirmation (one-time per provider), summary-derived titles, and `{SUMMARY}` / `{ACTION_ITEMS}` / `{DECISIONS}` template variables.

## 9. Storage & Markdown Conventions

### 9.1 Paths
- **Default notes directory:** `~/Documents/Jyst/` (user-configurable; e.g., an Obsidian vault).
- **Note filename:** `<App> - YYYY-MM-DD HH-mm.md` (e.g., `Zoom - 2026-12-24 10-00.md`). Sanitize for the filesystem, de-dupe collisions with ` - 2`, ` - 3`, …
- **Templates directory:** `~/Library/Application Support/dev.jyst.Jyst/templates/`
- **Audio spool / retained audio:** `~/Library/Application Support/dev.jyst.Jyst/audio/` (`0600`), subject to retention policy (default 7 days).
- **Models:** `~/Library/Application Support/dev.jyst.Jyst/models/`.

### 9.2 YAML Frontmatter (format v1)
```yaml
---
format_version: 1
date: 2026-12-24
start: 2026-12-24T10:00:00-08:00
duration_minutes: 42
app: Zoom
speakers: [You, Speaker 1]
language: en
---
```

**Format rules (contract):**
- `format_version: 1` is the only reserved key. Future versions bump this integer.
- Frontmatter values are flat scalars or simple lists of scalars — no nested objects, no arrays of objects. Keeps Markdown consumers (Obsidian, plain parsers) happy.
- Parsers **must tolerate unknown keys** so later versions can add fields without breaking older readers.

### 9.3 Default Note Structure (v0.1.0)

```markdown
# Zoom - 2026-12-24 10-00

## Transcript
**[00:00:00] You:** ...
**[00:00:04] Speaker 1:** ...
```

The default note is generated from an editable template; users may customize sections and ordering.

### 9.4 Template Variables (v0.1.0)
`{MEETING_DATE}`, `{MEETING_TIME}`, `{DURATION_MINUTES}`, `{APP}`, `{LANGUAGE}`, `{SPEAKERS}`, `{TRANSCRIPT}`.

v0.3.0 adds: `{TITLE}`, `{SUMMARY}`, `{ACTION_ITEMS}`, `{DECISIONS}`.

### 9.5 Audio Retention & Empty Captures
- **Delete recordings** options, used by these names everywhere: **Right after transcribing** (as soon as the note is saved), **After 7 days** (default), **After 30 days**, **Never**. Days count from the end of the recording.
- Every option waits for transcription: audio that has no note yet is kept until it is transcribed or the user discards it (§10.6).
- Deleting audio never deletes `.md` notes. Deleting a note is always a user-initiated filesystem action.
- Captures with no recognized speech are discarded immediately (audio deleted, “Nothing recorded” notice, no note written), independent of the retention setting.

## 10. Menu Bar App UX (v0.1.0)

### 10.1 Surfaces
- **Menu bar popover:** idle / recording state, elapsed time, lane level indicators, start/stop, detected-app prompt, audio health warnings. States and copy in §10.5.
- **Settings (v0.1.0 surface — all other settings deferred; design in §10.9):**
  - Audio input device (mic selection)
  - Auto-record toggle (“Start recording automatically when a call is detected”, off by default)
  - Silence timeout (default 60 s)
  - Delete recordings (default: After 7 days)
  - Notes directory (default `~/Documents/Jyst/`)
  - Speech model (status and download)
  - Permissions / diagnostics panel
  - **Copy consent notice** button (§10.2)
- **Onboarding:** zero-config first run with a subtle consent reminder (*“Please ensure you have permission from all participants before recording”*), permission requests, an optional speech model download, and the notes folder. Design in §10.10.

### 10.2 Copy Consent Notice (exact string)
The persistent **Copy consent notice** button in the menu/privacy settings copies exactly:

> Hi — I'm recording this meeting with Jyst (jyst.dev) so we can share accurate notes. The audio stays on my Mac. Please let me know if you'd prefer I don't record.

### 10.3 Tone
Calm, tactile, non-aggressive. Avoid words like *Kill, Cut, Stop-clutter, Overhear*. Show a clear recording indicator whenever capture is active. Empty-state copy: “Nothing recorded”. In-menu copy-to-clipboard confirmation (§10.5 utility rows): the row's label swaps verbatim to “Copied to clipboard” for ~1.5 s after a successful copy, then reverts; no system toast or notification.

### 10.4 Menu Bar Item
Reference: [`docs/design/states-light.png`](design/states-light.png), [`docs/design/states-dark.png`](design/states-dark.png). The pictures show layout and hierarchy; where they and this text differ, the text wins.

- **Icon:** the two-bar mark ([`docs/design/jyst-mark.svg`](design/jyst-mark.svg)), drawn as a template image so macOS adapts it to the menu bar. The mark itself is identical in every state and never animates.
- **Not recording:** icon only. This includes idle, call detected, transcribing, and note saved.
- **Recording:** the item widens to `[mark] [red dot] [elapsed time]`, e.g. `[mark] ● 41:19`. The mark always stays, to the left of the dot. The dot is system red and steady, not blinking.
- **Elapsed time:** `MM:SS` under one hour, with minutes always two digits (`00:00`, `04:07`), `H:MM:SS` from one hour (`1:02:03`), and `HH:MM:SS` from ten hours. With monospaced digits, the width changes only at one hour and again at ten hours.
- **Lane warning (§6.4):** an amber warning symbol appears between the mark and the dot. The dot and time stay visible, because recording continues on the healthy lane.
- **Visible whenever capture is active,** with the popover open or closed. It cannot be turned off.
- **VoiceOver:** the item reads its state, e.g. “Jyst, recording, 41 minutes”. Do not announce every second.

### 10.5 Popover States
Sentence case for all labels. Except for the two strings locked in §10.2 and §10.3, this is default copy and may be refined.

| State | Title | Content | Actions |
| --- | --- | --- | --- |
| Idle | Ready to record | “Jyst will ask when a Zoom or Teams call starts.” | **Start recording** |
| Call detected | Zoom call detected / Teams call detected | “Would you like to record this call?” | **Record**, Not now |
| Recording | Recording Zoom / Recording Teams + elapsed time | One row per lane: name, source, live level | **Stop** |
| Transcribing | Transcribing | Progress, “Both lanes are being transcribed on this Mac.” | None |
| No speech | Nothing recorded | None. The title is exact text (§10.3). Sticky for one popover view, then resets to Idle | None |
| Speech model needed | Waiting for the speech models | “Your recording is saved. Download the speech models (`<size>`) to turn it into a note.” `<size>` is the real combined download size — the Parakeet ASR bundle plus the offline Sortformer diarizer (e.g. 830 MB, §10.10). Shows progress while downloading | **Download**, Not now |
| Not enough space | Not enough disk space | “Free up some space on this Mac to record. Jyst needs at least 1 GB.” (§6.7) | **Try again** |
| Setup unfinished | Finish setting up | What is still missing, in words | **Continue setup** (opens §10.10) |

- **Always at the bottom:** Notes, Copy consent notice, Settings…, Quit Jyst. Notes reveals the latest unopened note in Finder (or opens `~/Documents/Jyst` when there is no unopened note); an accent-color dot before the label marks a note the user has not yet opened. Neither Settings… nor Quit Jyst binds a shortcut — see the "No Cmd+Q binding" bullet below for Quit, and the §10.9 Settings panel for the Settings entry.
- **On a successful transcribe,** the popover drops back to Idle. The dot on Notes is the success signal; clicking Notes reveals the new note and clears the dot.
- **Lane rows:** `You` shows the microphone actually in use (e.g. “Built-in microphone”). With AirPods or other Bluetooth headphones as the output, that is the built-in microphone even if another one is chosen in Settings (§6.5). `Others` shows the call app (e.g. “Zoom audio”).
- **Lane warning:** the affected row replaces its level with the amber symbol and says what is wrong in words. Denied and broken/desynced permissions get different text and link to diagnostics (§6.4). Denied can appear here when a permission is removed during a recording, or when a system audio denial is only discovered once recording starts (“Not checked yet”, §10.9).
- **Not now on a detected call** dismisses the prompt for that call only and closes the popover.
- **Auto-open on call detected.** When the state transitions to Call detected (either from Idle on a fresh call, or after a flow settles with a different active call), Jyst opens the popover automatically so the prompt is reachable without finding the menu-bar item. A direct Zoom↔Teams switch while the popover is already up does NOT re-open it.
- **Compact menu on call detected.** The Call detected state hides every utility row — Notes, Copy consent notice, Settings, Quit Jyst. Only the state header, the **Start recording** row, and the **Not now** row with its countdown are visible, to keep the time-sensitive decision uncluttered.
- **Start recording closes the popover.** The red dot and timer in the menu bar (§10.4) show that recording is on. If the recording cannot start, the popover opens again and says why.
- **Clicking elsewhere does not close the Call detected prompt.** People click around while joining a call, so the prompt stays until the user chooses, the countdown ends, the call ends, or the user closes it with the menu bar item. It follows the user to other Spaces and full-screen apps. Esc also closes it, but only while Jyst has keyboard focus: the prompt does not take focus from the call app. If the call ends first, the popover closes. In every other state, clicking outside closes the popover.
- **Closing the popover never dismisses a detected call.** Esc and toggling the status item close the popover but leave the call in Call detected; the countdown is cancelled on close so a hidden popover cannot silently time out. Re-opening the popover starts a fresh countdown.
- **Not-now countdown.** While the popover is open on the Call detected state and the mouse is outside it, a countdown ticks down in the Not now row as `Not now   28s`, monospaced digits right-aligned. Default 30 s; per-user override via `defaults write dev.jyst.Jyst dev.jyst.callDetectedTimeoutSeconds <seconds>` (clamped to [5, 300]); a Settings panel for the override lands with §10.9. Reaching 0 is treated as Not now (call id is dismissed, popover closes).
- **Hover pauses and hides the countdown.** When the mouse enters the popover, the countdown text disappears (row becomes plain `Not now`) and the ticker stops; when the mouse leaves, the row text and ticker resume from the paused value. Someone reading the prompt is never rushed and never sees the countdown flicker at them.
- **Native menu styling.** Every row is a full-width text-only Button with hover + pressed background states (no bordered buttons, no icons on rows). Primary actions use accent-color semibold text; destructive actions (Stop) use red semibold; utility rows use primary text color; disabled rows render in tertiary. Keyboard shortcuts render on the right using native glyphs (⌘, ⌥, ⇧) where a real shortcut exists.
- **No Cmd+Q binding for Quit Jyst.** Jyst is designed to run always-on; Quit is a rare utility action. The row stays in the menu but no shortcut glyph is shown.
- **Lane rows (You / Others) are temporarily not rendered.** `ChannelSignalMonitor` still drives the silent-debounce logic and the eventual amber warning, but the two rows are hidden until an input-level-meter redesign lands.
- **Not now on the speech model** returns the popover to Ready to record and keeps the audio. The Speech model needed state comes back the next time Jyst opens or another recording finishes. Until then, the model can be downloaded in Settings.
- **A new recording always takes priority** in the popover. Transcription of an earlier call continues in the background.
- **Popover position stays fixed** while it is open, even when the menu bar item changes width, so buttons do not move under the pointer.

### 10.6 Closing and Quitting
Reference: [`docs/design/quit-light.png`](design/quit-light.png), [`docs/design/quit-dark.png`](design/quit-dark.png).

- Closing the popover never affects a recording.
- **Quitting while recording asks first.** Recording continues until the user chooses, so the silence timeout (§6.3) pauses while the dialog is open and starts again after **Keep recording**:

| Button | What happens |
| --- | --- |
| **Transcribe and quit** (default, Return) | Stops recording, transcribes what was recorded, saves the note, then quits. Without the speech model, keeps the audio and quits right away |
| Quit without transcribing | Discards the recording: stops, deletes its audio immediately whatever the retention setting, and quits. No note is written, now or later |
| Keep recording (Esc) | Closes the dialog. Nothing changes |

- **Dialog copy:** title “Quit while recording?”, text “Jyst has recorded 41 minutes of this Zoom call. If you quit without transcribing, no note will be saved and the audio will be deleted.” Use the real duration and app; under one minute, say “less than a minute”. The wording may be refined, but it must always say that the audio will be deleted.
- **If the speech model is not downloaded,** the dialog adds: “The speech model is not downloaded yet, so your note will be created after you download it.”
- **After Transcribe and quit,** the popover shows the Transcribing state with “Jyst will quit when the note is saved.” A no-speech result (§6.3) quits after showing “Nothing recorded”. If the speech model is not downloaded yet, Jyst quits right away. The next time it opens, it shows the Speech model needed state (§10.5) and transcribes once the model is downloaded. If transcription fails, Jyst stays open and shows what went wrong; the audio is kept.
- **Quitting while transcribing, with no active recording,** needs no confirmation. The audio is kept and transcription resumes the next time Jyst opens.
- **Log out, restart, shut down, or a crash** must not lose a recording. Jyst does not hold up the system with the dialog: it keeps the audio already on disk and transcribes it the next time it opens.
- **Only the user can discard a recording that has not been transcribed yet.** Until then, its audio is never deleted automatically, whichever retention option is chosen (§9.5). It survives a crash, log out, restart, shutdown, or quitting while transcribing. *Quit without transcribing* is the one explicit discard, and it applies only to the recording in progress, not to earlier ones still waiting. Once transcription has run, a recording with no recognized speech is deleted automatically (§6.3, §9.5).

### 10.7 Color
Lane colors identify who is speaking and are used the same way everywhere: `You` is always apricot, `Others` is always aqua.

| Role | Light | Dark |
| --- | --- | --- |
| `You` lane fill | `#FFE0BF` | `#4A3A26` |
| `You` level | `#0C2A31` | `#FFB46A` |
| `Others` lane fill | `#C9EEEF` | `#134650` |
| `Others` level | `#0C2A31` | `#9FDFE2` |
| Primary button (white label) | `#0F4A56` | `#1F7485` |
| Warning text | `#8A5200` | `#FFC04D` |

- **Brand colors:** apricot `#FFB46A`, aqua `#9FDFE2`, petrol `#0F4A56`.
- **Red means recording, amber means something needs attention.** Never swap them.
- Color is never the only signal: lanes are always named, and warnings always have a symbol and text.
- Text on lane fills keeps a contrast ratio of at least 4.5:1.

### 10.8 Native Feel
- Use the system font, standard popover material, and native controls. Follow the system light/dark setting; there is no in-app theme switch.
- The brand shows only in the mark, the lane rows, and the primary button. Settings uses plain system styling.
- Respect Reduce Motion (no width or level animation), Reduce Transparency, and Increase Contrast.
- **Which artwork to use:** [`docs/design/jyst-mark.svg`](design/jyst-mark.svg) is a black template, only for places where the system supplies the color, such as the menu bar. Anywhere the mark appears in color (welcome window, About, dialogs), use the app icon.
- **App icon:** [`docs/design/jyst-app-icon.svg`](design/jyst-app-icon.svg) is full-bleed source artwork. Export it through Apple's current icon template, which supplies the corner shape and margins.

### 10.9 Settings Window
Reference: [`docs/design/settings-light.png`](design/settings-light.png), [`docs/design/settings-dark.png`](design/settings-dark.png).

One standard macOS settings window with no tabs. Changes apply immediately; there is no Save button.

| Section | Setting | Control and default |
| --- | --- | --- |
| Recording | Microphone | Menu of input devices. Default: System default |
| Recording | Start recording automatically when a call is detected | Switch. Default: off |
| Recording | Stop after silence | Menu: 30 seconds, 60 seconds (default), 2 minutes, 5 minutes |
| Notes and audio | Save notes in | Current folder + **Choose…**. Default: `~/Documents/Jyst` |
| Notes and audio | Delete recordings | Menu: Right after transcribing, After 7 days (default), After 30 days, Never |
| Notes and audio | Speech model | “Ready”, download progress, or **Download** with the size |
| Permissions | Microphone, System Audio Recording | Status in words + an action when something is wrong |
| Permissions | Audio check | **Check audio** button (§10.11) |
| Permissions | Consent notice | **Copy consent notice** button (§10.2) |

- **Under Microphone:** “With AirPods and other Bluetooth headphones, Jyst uses the Mac’s built-in microphone.” This explains §6.5; it is not an override.
- **Under Delete recordings:** “Notes are always kept.”
- **Changing the notes folder** affects new notes only. Existing notes are not moved. If the folder is missing or not writable when a note is saved, save to `~/Documents/Jyst` and say so.
- **During a recording,** a new microphone or silence setting applies from the next recording.
- **Permission status** (diagnostics, §6.4):

| Status | Meaning | Action |
| --- | --- | --- |
| Allowed | Granted, and sound arrives | None |
| Not allowed | Denied in macOS | **Open System Settings** |
| No sound arriving | Granted but broken/desynced | “Turn Jyst off and on again in System Settings.” + **Open System Settings** |
| Not checked yet | macOS does not report a status and nothing has been recorded | None. Never guess “Allowed” |

### 10.10 First Run
Reference: [`docs/design/first-run-light.png`](design/first-run-light.png), [`docs/design/first-run-dark.png`](design/first-run-dark.png).

One small “Getting started” window, shown once after installation. A popover would close as soon as macOS shows a permission prompt, and a new menu bar icon is easy to miss. **Installing stays lightweight:** nothing large downloads until the user asks for it, and everything here can be changed later in Settings.

- **Three rows, any order:** Microphone, Speech model, Save notes in. Each says why it is needed and shows its status. System Audio Recording is not a Getting Started row — macOS 14.2+ exposes no public pre-query API for it and the native prompt only fires when an app actually attempts a Core Audio Tap, so Jyst requests it in context on the user's first Start-recording click (same pattern Granola, Loopback and Audio Hijack use when they have a probe; Jyst will add a dedicated row back when Lane B's tap probe lands).
- **Permission prompts appear only after the user clicks Allow** on that row, never on launch. If a permission was denied, the row says “Not allowed” with the amber symbol and the button becomes **Open System Settings**.
- **The speech model downloads only after the user clicks Download** (size always shown). Show real progress in MB, and resume after an interruption or relaunch. On failure, show “Download paused. Check your internet connection.” + **Try again**. The size in the interface is the real download size, rounded to the nearest 10 MB; “630 MB” in the copy and pictures is an example, and `~630 MB` elsewhere in these docs is the approximate figure. v0.1.0 offers one model; the row leaves room for a choice of models later.
- **Save notes in** is already set to `~/Documents/Jyst`, with **Choose…** to change it.
- **Check audio** is an optional button below the rows (§10.11).
- **Consent reminder,** exact text: “Please ensure you have permission from all participants before recording”. Rendered as a thin grey hint below the rows, not an alarm card.
- **Done** is available once Microphone is allowed **and the selected speech model has finished downloading**. The save folder is optional; the speech model is a Done gate because transcription relies on it.
- **If Microphone is Not allowed,** Done stays unavailable until the user allows it in System Settings. The row updates by itself when they return, and they can still close the window and finish later.
- **After Done,** the window swaps in place to a brief “You’re all set” confirmation — a green check, a tray illustration showing the Jyst mark in the menu bar with a callout arrow, and a **Got it** button. No auto-close. The user dismisses with Got it or the red button, and the window closes.
- **Closing the window early** is fine. The popover shows the Setup unfinished state (§10.5) while a permission is known to be missing.
- No account, email, tour, or usage-data question.
- **Build order:** this window can come after the core recording flow. Until it exists, the Setup unfinished and Speech model needed popover states (§10.5) cover the same steps, and the consent reminder must still appear once before the first recording.

### 10.11 Audio Check
A short check that both lanes really hear sound, so problems show up before a real call.

- **Where:** an optional **Check audio** button in the Getting started window (§10.10) and in the Permissions section of Settings (§10.9). It never blocks **Done**, and is unavailable during a recording.
- **How:** Jyst plays a short, soft sound and listens for it on the `Others` lane, then asks the user to say something and listens on the `You` lane.
- **Result per lane, in words:** “Working” or “No sound arriving”, with the matching action from §10.9. A lane passes only if sound actually arrives; permission alone is not enough.
- **Permission prompts:** the first check may show the macOS System Audio Recording prompt. That is expected, because the user started it.
- **Nothing is kept.** Check audio is deleted as soon as the check ends and is never transcribed.
- **Limit:** it proves Jyst can capture system audio, not that a particular Zoom or Teams call will be captured.

## 11. MCP Server (Deferred to v0.3.0)

v0.3.0 ships a local read-only MCP stdio server (`jyst mcp`) exposing `list_meetings`, `search_transcripts`, `get_meeting`. Reference implementation: `modelcontextprotocol/swift-sdk` (as used by `r3dbars/transcripted`). Not in v0.1.0.

## 12. Privacy & Security
- Raw audio never leaves the Mac.
- v0.1.0 makes outbound network requests only to download the Parakeet model when the user asks for it. No other outbound network activity.
- Audio files use `0600` permissions and follow the retention policy.
- Consent reminder at onboarding, copyable consent notice in the menu, visible recording indicator whenever capture is active.
- Security reports go privately to `hello@jyst.dev` (never public issues).

## 13. Release, Signing & Distribution

### 13.1 v0.1.0 (free, not notarized)
Same approach as [`charlie0129/batt`](https://github.com/charlie0129/batt#installing-the-gui).
- **Build:** one local script makes a Release build of `Jyst.app`, signs it without a Developer ID, packs it into a DMG, runs the size check, and prints the DMG's SHA-256. It needs no Apple Developer Program membership.
- **Publish:** upload the DMG and its checksum to GitHub Releases, then update the version and SHA-256 of the cask in `jyst-dev/homebrew-tap`. The official Homebrew cask repository does not accept apps that fail Gatekeeper, so Jyst uses its own tap.
- **Publish only after the quality bar is met:** 20 real calls in a row with no failure (issue #61).
- **First open:** macOS blocks the app because it is not notarized. The README and release notes must say so plainly, say why, and give these steps in this order:
  1. Open Jyst once, then choose **Open Anyway** in System Settings → Privacy & Security.
  2. If macOS says the app is damaged, run `xattr -dr com.apple.quarantine /Applications/Jyst.app`.
- Never tell users to turn Gatekeeper off, and never remove the quarantine flag for them in the cask or the app.
- **Permissions after an update:** an ad-hoc signature changes with every build, so macOS may ask for Microphone and System Audio Recording again. Test whether signing every release with one free self-signed certificate avoids this; if it does, use it.
- **Release size check:** after signing, the script measures `Jyst.app` and the DMG and prints both sizes. The release fails if either is over 25 MB (25,000,000 bytes). App size is the logical size of its files, measured with `find Jyst.app -type f -print0 | xargs -0 stat -f %z | awk '{s+=$1} END {print s}'`; DMG size is `stat -f %z`. Symbolic links are deliberately not counted: they add only a few bytes, and the files they point to inside the app are already counted. Do not use `du`, which reports disk usage and can differ a lot. The signed release pipeline must call this same check before publishing anything. Raising the limit is a spec change, not a script tweak.

### 13.2 Signed Release (not scheduled)
Starts only when the owner decides Jyst is good enough. Needs the paid Apple Developer Program.
- **CI/release pipeline:** GitHub Actions builds the app, Developer ID signs it, notarizes and staples the app/DMG, publishes the DMG via GitHub Releases, and updates the Homebrew cask in `jyst-dev/tap`.
- **Secrets:** Developer ID certificate, notarization credentials, and tap repo token live only in GitHub Actions secrets — never in the repo.
- **Local fallback:** release may be run locally with the same sign → notarize → staple → publish steps if CI is unavailable.
- **Auto-updates:** Sparkle 2 with a signed EdDSA appcast.

## 14. Attribution & Licensing Hygiene

### 14.1 Copy Policy
Three MIT-licensed reference repos inform Jyst's architecture:
- `pasrom/meeting-transcriber` (© 2025 pasrom)
- `r3dbars/transcripted` (© 2026 r3dbars)
- `rokib16x/listnr` (© 2026 Rokibul Hasan)

**Lightweight, self-contained generic utilities may be copied verbatim** when *all* of the following hold:
- No Jyst-specific coupling (works as a library, not a feature module)
- Small enough to audit end-to-end (< ~500 LOC or clearly bounded)
- Source quality warrants adoption (Swift 6-ready, no dated APIs, no questionable patterns)
- No features we would need to strip out

Copied files require:
- A per-file attribution header on the first line(s):
  - `// Vendored from <org>/<repo>@<short-sha> (MIT, © <year> <holder>).` for unchanged copies
  - `// Adapted from <org>/<repo>@<short-sha> (MIT, © <year> <holder>).` when modified
- A `THIRD-PARTY-NOTICES.md` entry with upstream path, commit SHA, and license.

**Feature-adjacent or opinionated modules are inspiration only** — adapt the approach but write our own implementation, credited in the README Acknowledgments section.

### 14.2 v0.1.0 Vendored Items (planned, not yet in repo)
Verbatim copies, each with attribution header and `THIRD-PARTY-NOTICES.md` entry:
- `Packages/AudioTap/` ← `pasrom/meeting-transcriber/tools/audiotap/`
- `Sources/JystAudio/ChannelHealthMonitor.swift` ← `pasrom/.../Audio/ChannelHealthMonitor.swift`
- `Sources/JystAudio/SilentRecordingMonitor.swift` ← `pasrom/.../Audio/SilentRecordingMonitor.swift`
- `Sources/JystAudio/ResampleCache.swift` ← `rokib16x/listnr/Sources/ListnrCore/Audio/ResampleCache.swift`
- `Sources/JystAudio/EnergyVAD.swift` ← `rokib16x/listnr/Sources/ListnrCore/Audio/EnergyVAD.swift`

### 14.3 Inspiration-Only Items
- Call detection design: `pasrom/.../Detection/PowerAssertionDetector.swift`
- Markdown format contract: `r3dbars/transcripted/docs/capture-format.md` + `TranscriptFormatter.swift`
- FluidAudio ASR + Sortformer wiring: `pasrom/.../SpeechProcessing/ParakeetEngine.swift` and diarizer

### 14.4 Repository Housekeeping
- `LICENSE` (MIT) is present at the repository root.
- `THIRD-PARTY-NOTICES.md` is populated in the same PR that first introduces a direct dependency or vendored file.
- README Acknowledgments credits all three reference repos.

## 15. Pre-Release Checklist (v0.1.0)
- [ ] Vendor `Packages/AudioTap/` + all per-file verbatim copies listed in §14.2; verify attribution headers.
- [ ] Populate `THIRD-PARTY-NOTICES.md` with every direct SwiftPM dependency, every vendored file (upstream path + commit SHA), and the Parakeet model's license.
- [ ] Verify `format_version: 1` frontmatter is emitted and round-trips through a parser that ignores unknown keys.
- [ ] Verify exact UI copy for consent reminder, Copy consent notice (§10.2), and “Nothing recorded”.
- [ ] Verify the menu bar item, every popover state, Settings, and first run against §10.4–§10.11 in light and dark mode, including a call longer than one hour and a lane warning.
- [ ] Verify all three choices in the quit dialog, and that quitting while transcribing, a restart, or a crash loses no audio and transcription resumes on next launch (§10.6).
- [ ] Verify the release size check passes, and that it fails the build when given an app over 25 MB (§13).
- [ ] Verify macOS 14.2 minimum build and run on real Apple Silicon hardware.
- [ ] Verify end-to-end recording of a native Zoom call and a native Teams call. For Teams, test “Meet now”, a scheduled meeting joined from the calendar, and an incoming call: both lanes must contain speech each time.
- [ ] Verify a recording stops by itself when the call ends, before the silence timeout, for both Zoom and Teams (§6.3).
- [ ] Verify each **Delete recordings** option removes audio on time, keeps notes, and never removes audio that has no note yet (§9.5).
- [ ] Verify echo handling on built-in speakers: the other side's words do not appear as `You`, and words spoken over them are kept. Repeat with headphones (§6.6).
- [ ] Verify recording does not start with less than 1 GB available, and that running out of space mid-recording keeps the captured audio (§6.7).
- [ ] Verify the audio check reports each lane correctly when it works and when its permission is off, and leaves no audio behind (§10.11).
- [ ] Verify the release script builds `Jyst.app` and the DMG from a clean checkout (§13.1).
- [ ] On a Mac that has never run Jyst, install from the DMG and from Homebrew by following only the README, then record a call (§13.1).
- [ ] Update an installed copy to a newer build and confirm the documented permission behaviour (§13.1).

## 16. Testing (Automated Quality Gates)

Jyst is a transcription product; silent model-quality regressions are the failure mode most likely to ship. A recording that is silent, incomplete, or out of step is the other. The automated test strategy runs in four tiers:

- **Default tier** — pure Swift unit tests and the local `scripts/precheck.sh` (toolchain pins, build, tests, swift-format, Periphery). Runs on every revision, fast, no model required.
- **Scenario tier** — in-process integration tests that swap the audio recorders and CoreAudio routing for canned-PCM fakes. Proves the microphone choice and the fakes themselves; it does not record real audio, so it cannot show that capture works. Runs as part of the default tier (committed fixtures ~1 MB total; under 100 ms).
- **Capture tier** — the capture rig (§16.6). Records real audio through both lane recorders and checks the files. Needs a real microphone and speakers; opt-in, not in `precheck.sh`. Run it after any change to capture.
- **Opt-in tier** — the ASR-quality harness. Runs the full file → ASR → Markdown pipeline on a corpus of `<name>.wav` + `<name>.ref.txt` pairs and asserts Word Error Rate ≤ baseline. Needs the ~630 MB Parakeet model and a corpus; not in `precheck.sh`.

### 16.1 Headless driver

A SwiftPM executable target (`jyst-headless`) exposes the transcription pipeline without AppKit, menu-bar, mic, or Core Audio Tap dependencies:

```
swift run jyst-headless --input call.wav --out out.txt [--format plain|markdown]
```

This is the exact `JystTranscription.Transcriber` the shipped app uses; only the audio-capture edge is swapped for a file reader. Shared-code regressions between the harness and the production path surface the same way.

Lane B (diarized) and two-lane invocations (`--mic` + `--sys`) land alongside Lane B and Sortformer, respectively. Until then the harness is Lane A only.

### 16.2 Scenario harness

Default-tier integration tests under `Tests/JystAudioTests/` (`RecordingCoordinatorScenarioTests`). The harness exercises the audio layer by injecting three DI seams:

- `AudioRouting` — struct-of-closures wrapping the four CoreAudio reads SPEC §6.5's picker makes. Tests script a device matrix (built-in mic + speakers, AirPods both sides, headless-Mac single-BT-input) and assert the picker's decision.
- `LaneARecording` / `LaneBRecording` — protocols the coordinator depends on. `MicRecorder` and `SystemAudioRecorder` conform to them in production; `CannedPCMLaneARecorder` and `CannedPCMLaneBRecorder` (in the test target) read a committed PCM fixture and pump it through the same `onInputBuffer` / `liveSink` contracts, writing the exact on-disk byte formats (Int16 LE for Lane A, Float32 LE for Lane B).

Fixtures live under `Tests/JystAudioTests/ScenarioFixtures/` and are committed to the repo so `swift test` works on any clean checkout. Fixtures are regenerated via `scripts/seed-scenarios.sh` (macOS `say` + `afconvert` + `dd` for a pure-zero silence track) — deterministic but not a quality signal; ASR quality still runs through §16.3 on real audio.

Full coordinator-level end-to-end (tapPrimary → runStartFlow → recording → tapPrimary → runStopFlow → session files + Markdown) stays manual for now, because `RecordingCoordinator` lives in the non-SwiftPM JystApp target. When an XCUITest bundle lands it absorbs those scenarios.

### 16.3 Quality harness

Opt-in test target `JystAsrQualityTests`. Gated via env var:

```
JYST_ASR_TESTS=1 swift test --filter JystAsrQualityTests
```

- Reads `<corpus>/*.wav` + `<corpus>/*.ref.txt` from `.local/testdata/corpus/` (git-ignored), or the directory named by `JYST_TESTDATA_DIR`.
- Computes WER per sample with a Levenshtein helper (normalizes case + punctuation).
- Baselines live in `Tests/JystAsrQualityTests/baselines.json` — tracked in the repo so threshold changes land under code review, not next to the git-ignored audio. Sample-specific thresholds override a `default`; both override a project-wide fallback of 0.20 WER when the file is missing entirely.
- Diarization Error Rate (DER) joins when Sortformer wiring lands; same pattern, per-sample RTTM references.
- ROUGE-L for summarization joins when summarization lands; same pattern, `<name>.summary.ref.txt` alongside the audio.

### 16.4 Corpus sourcing

Audio files and the Parakeet model are **not** checked in. Two scripts seed the corpus:

- `scripts/fixture-say.sh` — generates a deterministic TTS smoke fixture via macOS `say` + `afconvert`. Proves the harness plumbing on any clean checkout; WER on TTS is not a quality signal.
- `scripts/fetch-testdata.sh` — pulls LibriSpeech dev-clean (CC-BY-4.0) on explicit confirmation and extracts 10 clips. User-driven; nothing downloads automatically.

Custom corpora drop into `.local/testdata/corpus/` as `<stem>.wav` + `<stem>.ref.txt` pairs. The harness picks them up without configuration.

### 16.5 CI posture

The quality harness is **local-only**. GitHub-hosted macOS runners cannot reliably download the model, and the corpus is deliberately git-ignored. Same posture as `scripts/precheck.sh` — the merge gate is the author's machine. External contributors re-run the harness before opening a PR; when Jyst picks up a self-hosted Mac mini runner, the quality harness moves there alongside the rest of the local gate.

### 16.6 Capture rig

```
./scripts/capture-rig.sh [scenario ...] [--keep-audio]
```

Records real audio with the shipped `MicRecorder` and `SystemAudioRecorder`, then checks `laneA.pcm` and `laneB.pcm` directly, without speech recognition.

- **Lane B source:** a stand-in call app whose helper processes play a different frequency sweep for each participant.
- **Lane A source:** sweeps played through the speakers, which the microphone hears in the room.
- **Scenarios:** several participants, an audio process that starts mid-recording, a call app that plays nothing at first, a microphone change, and an output change.
- **Checks:** every sweep is in the right lane; the local sweeps are not in Lane B; neither lane stops early; each lane keeps time and lines up with the other to within 0.2 s. A silent lane fails, and is never skipped.

macOS ties the Microphone and System Audio Recording permissions to the app's signature. The script signs the rig with a certificate it creates in `.local/capture-rig/`, so the permissions are asked for once and survive rebuilds. `swift test` cannot do this, which is why the rig is a separate app.

**What it does not cover:** call detection, `RecordingCoordinator`, real Zoom and Teams calls, and Bluetooth devices. Those still need a real call through `Jyst.app`.
