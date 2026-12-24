# Jyst — Product & Architecture Specification

> **Status:** v0.1.0 pre-implementation. This file is the source of truth for v0.1.0 product and architecture decisions. `AGENTS.md` summarizes guardrails for agents; `.local/research/competitors.md` contains supporting research (git-ignored).

## 1. Branding & Ecosystem
- **Product name:** Jyst (lowercase in prose/CLI: `jyst`)
- **Bundle ID:** `dev.jyst.Jyst`
- **Domain:** `jyst.dev` (email: `hello@jyst.dev`)
- **Homebrew Cask:** `brew install --cask jyst-dev/tap/jyst`
- **License:** MIT
- **Positioning:** Always reference as `Jyst (jyst.dev)` in launch posts to avoid search collision with JYSK/jyst.ai.

## 2. Locked v0.1.0 Decisions

| Area | Decision |
| --- | --- |
| Transcription (ASR) | **Parakeet TDT 0.6B v3** (~630 MB) via FluidAudio (CoreML/ANE) as default; **WhisperKit large-v3-turbo** (~1 GB) selectable for 99+ languages. Auto-detect language per recording, fallback to English when uncertain. Model weights downloaded on first run (not bundled in the ~20 MB app). |
| Diarization | **Sortformer** via FluidAudio (overlap-aware) on Lane B only. Known-speaker suggestions use a **≥ 0.70 cosine similarity** threshold; the user always confirms or overrides. |
| Summarization | **No bundled local LLM.** User chooses local **Ollama / LM Studio**, **BYOK** (OpenAI, Anthropic, OpenRouter) with keys in macOS Keychain, or **transcript-only**. Ship one recommended default model per cloud provider (updated via app releases) with an editable model-ID override in Settings. Explicit confirmation before the first cloud request to a provider (§8.2). |
| Raw audio retention | **Auto-delete after 7 days** by default. Configurable in Settings: keep forever / 7 days / 30 days / delete immediately. Markdown notes are never deleted with audio. |
| Recording start trigger | **Prompt to record** when a supported call is detected. Manual start is always available. Settings includes an **off-by-default global toggle**: “Start recording automatically when a call is detected”; when enabled, Jyst still shows a notification and the recording indicator. |
| Empty / no-speech captures | Save any capture that contains recognized speech, regardless of length. If speech detection finds nothing, delete the audio and show a brief **“Nothing recorded”** notice instead of writing an empty note. |
| Tier-1 apps (v0.1.0) | **Zoom (native), Microsoft Teams (native), Google Meet (browser)**, plus browser Zoom/Teams. All other apps support manual system-audio capture on a best-effort basis. |
| App UI surface | **Menu bar popover + Settings**. No main library window in v0.1.0; notes are browsed in Finder/Obsidian or via MCP. |
| Code layout | **SwiftPM package** (`JystAudio`, `JystCore`, `JystMCP`, `jyst` CLI) + **thin Xcode app target**. Unit tests run with `swift test`. |
| MCP surface | Read-only stdio server `jyst mcp` exposing three tools: `list_meetings`, `search_transcripts`, `get_meeting`. |
| Note format & title | YAML frontmatter + template-driven summary (action items, decisions) + timestamped, speaker-labeled transcript. `<Title>` comes from a concise summary title; fallback is `<App> - <date/time>` (e.g., `Zoom - 2026-12-24 10-00`). Sanitize for the filesystem and de-dupe collisions with ` - 2`, ` - 3`, … |
| Silence timeout | **60 seconds** default, configurable in Settings. |
| Consent UX | One-time first-run consent reminder card, persistent **Copy consent notice** button (exact copy in §10), and a clear recording indicator in the menu bar. |
| Releases & updates | **Sparkle 2** signed appcast for direct/Homebrew builds; **GitHub Actions** builds, Developer ID signs app + CLI, notarizes and staples, publishes DMG, updates appcast and Homebrew cask (§13). |

## 3. Lessons Learned from Open-Source Competitors (e.g., RecapAI/Recap)
- **Avoid heavy setup:** Users must download the `.dmg` / install via `brew` and click Record immediately.
- **Keychain first:** Never rely on environment variables or manual config files for API keys.
- **Modular audio layer:** Isolate Core Audio Taps and call-state detection into a clean, testable Swift module (`Sources/JystAudio/`).
- **Never pre-mix lanes:** Mixing mic and system audio causes ASR hallucination during overlapping speech. Keep Lane A (Mic = `You`) and Lane B (System/App = `Others`) as separate 16 kHz mono streams; diarize Lane B only.
- **No virtual audio drivers:** Use Core Audio Taps (`CATapDescription`, macOS 14.2+) targeting specific meeting app processes. Avoid Screen Recording permission.
- **Spill to disk:** Stream raw PCM to temporary disk files (`0600`) instead of buffering in RAM (~460 MB/hour hazard).
- **TCC health checks:** Permissions can appear granted but deliver digital silence (`≤ -90 dBFS`) or zero buffers after updates. Monitor per-channel RMS/buffer delivery and distinguish *denied* from *broken/desynced*.
- **AirPods HFP protection:** When AirPods/Bluetooth headphones are the output device, default the microphone to the Mac's built-in mic to avoid low-bitrate HFP/SCO call mode; allow override in Audio Settings.

## 4. Platform, Permissions & Distribution
- **Target:** macOS 14.2+ (required for Core Audio Taps), Apple Silicon (M1+), native Swift 6 + SwiftUI, no Electron/Python runtime.
- **Permissions:** Microphone (`AVAudioEngine`) and System Audio Recording (Core Audio Taps). No Screen Recording permission required.
- **Distribution:** Homebrew cask `jyst-dev/tap/jyst` and signed/notarized `.dmg` published via GitHub Releases. Auto-updates via Sparkle 2 (§13).
- **App size target:** ~20 MB excluding downloaded speech models.

## 5. Architecture & Project Layout

SwiftPM package with a thin Xcode app target (planned layout):

```
Package.swift
Sources/
  JystAudio/   # Core Audio Taps, AVAudioEngine mic, call detection, silence detector, TCC health
  JystCore/    # Recording session orchestration, storage, templates, Keychain, ASR/summarization
  JystMCP/     # Read-only MCP server implementation
  jyst/        # CLI entrypoint (`jyst mcp`)
  JystApp/     # SwiftUI menu bar app (thin Xcode target)
Tests/
```

## 6. Audio Capture Pipeline

### 6.1 Dual Lanes
- **Lane A (Mic → `You`):** `AVAudioEngine` input, 16 kHz mono.
- **Lane B (System/App → `Others`):** Core Audio Tap targeting the active call process, 16 kHz mono.
- Run ASR independently on each lane; never mix before transcription.
- Spool raw buffers to local disk files with `0600` permissions during recording; do not hold sessions in RAM.

### 6.2 Call Detection (No Screen Recording Permission)
- **Native apps (Zoom, Microsoft Teams):** monitor macOS power assertions held by the call process; read no window titles.
- **Browser calls (Google Meet, web Zoom/Teams):** opt-in mic-activity heuristic (browser power assertions are not reliable).
- **Other apps (Slack Huddles, FaceTime, Discord, WhatsApp):** not detected in v0.1.0; manual start + system-audio capture only.
- On detection, show a menu bar prompt/notification to start recording (default). Manual start via menu bar/hotkey is always available.
- **Auto-record setting:** off-by-default global toggle “Start recording automatically when a call is detected”; when enabled, start immediately but still show a notification and the persistent recording indicator.

### 6.3 Dual Auto-Stop
- Stop when the detected call process/assertion ends **or** when Lane A + Lane B remain silent for the configured timeout (**60 s default**).
- On stop, finalize the session and trigger background transcription/diarization/summarization.
- Silence monitoring is per-channel so a stale TCC grant does not mask an active call.
- **No-speech captures:** after processing, if neither lane yields recognized speech, delete the audio and show a brief “Nothing recorded” notice; do not write a note.

### 6.4 TCC Health & Audio Diagnostics
- Monitor buffer delivery and RMS levels per channel independently.
- Surface a visual warning in the menu bar icon (e.g., red tint on top/bottom bars) if one channel drops to zero buffers or digital silence while the other is active.
- Distinguish denied vs broken/desynced permissions in diagnostics.

### 6.5 AirPods / Bluetooth Protection
- Default to the Mac's built-in microphone when AirPods/Bluetooth headphones are the active output device; expose override in Audio Settings.

## 7. Transcription, Diarization & Vocabulary
- **Default ASR:** Parakeet TDT 0.6B v3 via FluidAudio (CoreML/ANE), ~630 MB download, fast on Apple Silicon.
- **Optional ASR:** WhisperKit large-v3-turbo (CoreML/ANE, 99+ languages), ~1 GB download, selectable in Settings. No HuggingFace token required.
- **Language:** auto-detect per recording; fall back to English when detection is uncertain.
- **Model delivery:** downloaded on first run into `~/Library/Application Support/dev.jyst.Jyst/models/` (network used only for model downloads or configured cloud summaries).
- **Diarization:** **Sortformer** via FluidAudio (overlap-aware) on Lane B only. Lane A is always `You`.
- **Speaker naming:** `Speaker 1...N` in transcripts. Users may rename speakers; local voice embeddings (`~/Library/Application Support/dev.jyst.Jyst/voices/`) suggest a known speaker when cosine similarity is **≥ 0.70**. Suggestions are always user-confirmed or overridden—never auto-applied silently. Embeddings never leave the Mac.
- **Vocabulary:** user-editable glossary at `~/Library/Application Support/dev.jyst.Jyst/vocabulary.json` for boosting domain jargon/names and post-pass spelling normalization.
- Speaker labels are applied before assembling the transcript; per-lane timestamps are merged into a single chronological transcript.

## 8. Summarization & LLM Layer
- Audio stays local. Only transcript text (with speaker labels) is sent to a summarization provider.
- **Modes:**
  1. **Local (optional):** Ollama or LM Studio via user-configured local endpoint.
  2. **BYOK cloud:** OpenAI, Anthropic, or OpenRouter. API keys stored only in macOS Keychain (service `dev.jyst.Jyst`, account = provider ID). Never read from environment variables or config files.
  3. **Transcript-only:** default when no summarizer is configured; no network request.
- If summarization fails, the note still saves with frontmatter + transcript and the error is surfaced non-destructively.

### 8.1 Default Cloud Models
- Ship one recommended default model per cloud provider (OpenAI, Anthropic, OpenRouter), updated via app releases.
- Users can override the model ID in Settings; invalid model errors surface non-destructively and leave the transcript note intact.

### 8.2 First-Cloud-Send Confirmation
Before the first request to a cloud provider, show a one-time confirmation:

- **Title:** `Send transcript to <Provider>?`
- **Body:** `Jyst will send this meeting’s transcript text to <Provider> to generate a summary. Your audio never leaves this Mac. You can change or remove this provider anytime in Settings.`
- **Buttons:** `Send Transcript` / `Cancel`

Choosing **Cancel** sends nothing and keeps the provider unconfirmed. Acknowledgment is stored per provider; removing the provider’s API key resets the disclosure state.

## 9. Storage & Markdown Conventions

### 9.1 Paths
- **Default notes directory:** `~/Documents/Jyst/` (user-configurable, e.g., Obsidian vault).
- **Note filename:** `YYYY-MM-DD HH-mm - <Title>.md`
- **Templates directory:** `~/Library/Application Support/dev.jyst.Jyst/templates/`
- **Vocabulary:** `~/Library/Application Support/dev.jyst.Jyst/vocabulary.json`
- **Audio spool / retained audio:** `~/Library/Application Support/dev.jyst.Jyst/audio/` (`0600` file permissions), subject to retention policy (default 7 days; deletion never removes notes).
- **Models:** `~/Library/Application Support/dev.jyst.Jyst/models/`
- **Voice embeddings:** `~/Library/Application Support/dev.jyst.Jyst/voices/`

### 9.2 YAML Frontmatter (default)
```yaml
---
date: 2026-12-24
start: 2026-12-24T10:00:00-08:00
duration_minutes: 42
app: Zoom
speakers: [You, Speaker 1]
language: en
---
```

### 9.3 Title & Default Note Structure
- **`<Title>` derivation:** use the concise title returned by the summarizer (e.g., `Weekly Product Sync`). When no summarizer is configured or it returns no title, fall back to `<App> - <date/time>` (e.g., `Zoom - 2026-12-24 10-00`). Strip filesystem-unsafe characters and de-dupe filename collisions with ` - 2`, ` - 3`, ...

```markdown
# 2026-12-24 10-00 - <Title>

## Summary
...

## Action Items
- [ ] ...

## Decisions
- ...

## Transcript
**[00:00:00] You:** ...
**[00:00:04] Speaker 1:** ...
```

The default note is generated from an editable template; users can customize sections and ordering.

### 9.4 Template Variables
`{TITLE}`, `{MEETING_DATE}`, `{MEETING_TIME}`, `{DURATION_MINUTES}`, `{APP}`, `{LANGUAGE}`, `{SPEAKERS}`, `{SUMMARY}`, `{ACTION_ITEMS}`, `{DECISIONS}`, `{TRANSCRIPT}`.

### 9.5 Audio Retention & Empty Captures
- Default: auto-delete raw audio after 7 days. Settings options: keep forever / 7 days / 30 days / delete immediately.
- Deleting audio never deletes `.md` notes. Deleting a note is always a user-initiated filesystem action.
- Captures with no recognized speech are discarded immediately (audio deleted, “Nothing recorded” notice, no note written), independent of the retention setting.

## 10. Menu Bar App UX (v0.1.0)
- **Menu bar popover:** idle / recording state, elapsed time, lane level indicators, start/stop, detected-app prompt, audio health warnings.
- **Settings:** audio input (AirPods override), ASR engine + language, auto-record toggle (“Start recording automatically when a call is detected”, off by default), summary provider/key/model override, template management, notes directory, vocabulary, auto-stop silence timeout, audio retention policy, diagnostics/permissions.
- **Onboarding:** zero-config first run with a subtle consent reminder (*“Please ensure you have permission from all participants before recording”*), permission requests, and model download progress.
- **Consent:** persistent **Copy consent notice** button (no OAuth or chat integrations) copies exactly:
  > Hi — I'm recording this meeting with Jyst (jyst.dev) so we can share accurate notes. The audio stays on my Mac. Please let me know if you'd prefer I don't record.
- **Tone:** calm, tactile, non-aggressive; avoid words like *Kill, Cut, Stop-clutter, Overhear*. Clear recording indicator whenever capture is active.
- **Empty-state copy:** show “Nothing recorded” when speech detection finds nothing.

## 11. MCP Server (`jyst mcp`)
- Local stdio MCP server, strictly **read-only**. Operates only within the configured notes directory; never reads, modifies, or deletes audio files, and exposes no write/delete tools.
- Tools exposed in v0.1.0:
  - `list_meetings(limit?, since?, until?, app?, speaker?)` → `[{ id, title, date, start, duration_minutes, app, speakers, path }]`
  - `search_transcripts(query, limit?, since?, until?, app?, speaker?)` → `[{ id, title, timestamp, speaker, snippet }]`
  - `get_meeting(id)` → `{ id, title, path, frontmatter, markdown, transcript: [{ timestamp, speaker, text }] }`
- IDs are stable identifiers derived from note files; `markdown` is the rendered note content.

## 12. Privacy & Security
- Raw audio never leaves the Mac. Network access occurs only for model downloads and explicitly configured/confirmed cloud summarization.
- API keys live only in macOS Keychain.
- Audio files use `0600` permissions and follow the retention policy.
- Consent reminder at onboarding, copyable consent notice in the menu, and visible recording indicator.
- Cloud summarization disclosure is shown one-time per provider before any transcript text is sent.
- Security reports go privately to `hello@jyst.dev` (never public issues).

## 13. Release, Signing & Updates
- **Auto-update:** Sparkle 2 with a signed (EdDSA) appcast for direct and Homebrew builds.
- **CI/release pipeline:** GitHub Actions builds the app and CLI, Developer ID signs both, notarizes and staples the app/DMG, publishes the DMG + appcast, and updates the Homebrew cask in `jyst-dev/tap`.
- **Secrets:** Developer ID certificate, notarization credentials, Sparkle EdDSA private key, and tap repo token live only in GitHub Actions secrets—never in the repo.
- **Local fallback:** release may be run locally with the same sign → notarize → staple → publish steps if CI is unavailable.

## 14. Attribution & Licensing Hygiene
- Reference projects (`pasrom/meeting-transcriber`, `r3dbars/transcripted`, `rokib16x/listnr`) are MIT-licensed; credit architectural inspiration in README (Acknowledgments section) without copying code verbatim.
- `LICENSE` (MIT) is present at the repository root; `THIRD-PARTY-NOTICES.md` exists as a maintained skeleton.
- Before public release: populate `THIRD-PARTY-NOTICES.md` with every direct Swift package dependency (exact license verified from its `LICENSE`) and any downloaded model weights, and update the acknowledgments if needed.

## 15. Pre-Release Checklist
All v0.1.0 product and architecture decisions are resolved (no open decisions remain). Before public release:

- [ ] Confirm resolved model revisions for Parakeet TDT 0.6B v3, WhisperKit large-v3-turbo, and Sortformer; record their license terms in `THIRD-PARTY-NOTICES.md` and update §2/§7 pins if revisions change.
- [ ] Populate `THIRD-PARTY-NOTICES.md` with every direct Swift package dependency.
- [ ] Add the GitHub Actions release workflow and secrets; verify notarized DMG and Sparkle appcast update end-to-end.
- [ ] Verify exact UI copy in onboarding/settings: consent reminder, Copy consent notice, “Nothing recorded”, and first-cloud-send confirmation (§8.2, §10).
