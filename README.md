# Jyst (`jyst.dev`)

**Weightless, local-first AI meeting recorder and note-taker for macOS.**  
Captures system audio and your microphone natively via Core Audio Taps, transcribes on Apple Silicon, and saves clean Markdown notes directly to your Mac—**no meeting bots, no cloud uploads by default, no account required.**

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Platform: macOS 14.2+](https://img.shields.io/badge/platform-macOS%2014.2%2B-lightgrey.svg)](https://jyst.dev)
[![Status: Pre-release](https://img.shields.io/badge/status-pre--release-orange.svg)](#roadmap)

---

## Why Jyst?

Most AI meeting tools either send a visible bot into your call or stream every word of your private conversations to third-party servers. **Jyst** lives quietly in your macOS Menu Bar, captures audio locally at the OS level, and turns calls into plain Markdown files you own forever.

* **No Bots, No Chat Spam:** Records via native macOS **Core Audio Taps**—nothing joins your call or posts messages in chat. v0.1.0 detects **native Zoom and Microsoft Teams** calls and prompts you to record (with an off-by-default auto-record toggle in Settings). Browser-based calls are planned for v0.2.0 and other apps for v0.3.0.
* **Dual Auto-Stop:** Automatically finishes recording when the call ends or after **60 seconds of silence** (configurable), so you never end up with a 6-hour empty file. Captures with no recognized speech are discarded with a brief "Nothing recorded" notice.
* **Isolated Audio Lanes:** Keeps your microphone (`You`) and system audio (`Others`) on separate tracks before transcription for clean speaker separation. Only the system-audio lane is diarized (`Speaker 1...N`) using overlap-aware Sortformer.
* **Local-First Transcription:** Transcribes on-device with **Parakeet TDT 0.6B v3** (FluidAudio, CoreML/Neural Engine); language is auto-detected with English fallback. v0.1.0 saves the transcript only — on-device and BYOK summarization are planned for v0.3.0.
* **Plain Markdown:** Saves structured `.md` files straight to `~/Documents/Jyst` (or your Obsidian vault) with YAML frontmatter (`format_version: 1`, flat-only, forward-compatible), timestamped transcripts, and customizable templates. Raw audio is deleted after **7 days** by default (configurable; notes are always kept).
* **Permissions You Can Trust:** Requires Microphone and System Audio Recording permissions—no Screen Recording permission, no Accessibility permission. Live TCC health checks warn if a lane goes silent due to stale permissions, and AirPods users default to the built-in mic to avoid low-quality Bluetooth HFP mode.

---

## Installation

> **Note:** Jyst is currently in active pre-release development (`v0.1.0` coming soon). This repository currently contains product documentation; see [`docs/SPEC.md`](docs/SPEC.md) for locked v0.1.0 decisions.

There is no download yet. v0.1.0 will be published once it has proven itself on real calls, as a DMG on GitHub Releases and through Homebrew:

```bash
brew install --cask jyst-dev/tap/jyst
```

The first releases will not be notarized by Apple, because that needs a paid Apple Developer membership. macOS will block Jyst the first time you open it:

1. Open Jyst once, then choose **Open Anyway** in **System Settings → Privacy & Security**.
2. If macOS says the app is damaged, run `xattr -dr com.apple.quarantine /Applications/Jyst.app`, then open it again.

If you would rather not do that, you can build Jyst from source.

### Requirements
* Mac with Apple Silicon (M1 or newer)
* macOS 14.2 (Sonoma) or later
* Network access once, to download the speech model (~630 MB)

---

## Roadmap

**v0.1.0 (MVP) — cover one use case, be great at it:**

* [ ] Native SwiftUI menu bar app (`dev.jyst.Jyst`) — menu bar popover + Settings
* [ ] Dual-lane audio capture (Core Audio Taps + AVAudioEngine with AirPods HFP protection)
* [ ] Call detection for **native Zoom and Teams** with prompt-to-record + off-by-default auto-record toggle
* [ ] Dual Auto-Stop detector (call process/assertion end + 60 s silence timeout) & no-speech discard
* [ ] On-device transcription (Parakeet TDT 0.6B v3 via FluidAudio) & Sortformer diarization (`Speaker 1..N`)
* [ ] Recovery of unfinished recordings after a quit, restart, or crash
* [ ] Echo handling for calls on speakers, low disk space check, and an optional audio check
* [ ] Customizable Markdown templates, YAML frontmatter with `format_version: 1`, and 7-day default audio retention
* [ ] DMG on GitHub Releases + Homebrew cask in Jyst's own tap (not notarized), with a 25 MB size check

**v0.2.0 (planned) — more calls, better names:**

* Browser call detection (Google Meet, browser Zoom/Teams)
* Naming speakers after a call
* Custom vocabulary
* Run your own command when a note is saved

**v0.3.0 (planned) — do more with notes:**

* Remembered voices and known-speaker suggestions
* Summarization (Ollama / LM Studio / BYOK OpenAI / Anthropic / OpenRouter via macOS Keychain) and summary-derived titles
* CLI and local read-only MCP stdio server (`jyst mcp`)
* WhisperKit multilingual ASR option
* Other call apps (Slack Huddles, FaceTime, Discord, WhatsApp)

**Signed release (not scheduled):** Developer ID signing, notarization, and Sparkle 2 auto-updates.

**Not planned:** dictation, autocomplete, screen capture, in-app chat, cloud sync, or team workspaces. See [`docs/SPEC.md`](docs/SPEC.md) §2.1.

---

## Privacy & Legal Notice

* **100% Local Audio:** Your raw audio never leaves your Mac. Recordings are spooled to disk locally and deleted after 7 days by default (configurable: right after transcribing, after 7 or 30 days, or never)—your Markdown notes are always kept.
* **No Silent Cloud Uploads:** Outbound network requests happen only when downloading open-source model weights or when you explicitly configure and confirm a cloud LLM provider for text summarization. Only transcript text is sent, never audio.
* **Consent & Defaults:** Jyst shows a consent reminder during first-run onboarding, keeps a one-click **Copy consent notice** button in the menu, and displays a clear indicator while recording. Cloud summarization shows a one-time per-provider confirmation before sending any transcript text. Depending on your jurisdiction (such as two-party/all-party consent states or GDPR regions), recording a conversation without the consent of all participants may be restricted or illegal. **You are responsible for complying with applicable local laws and informing participants when required.**

---

## Testing

Default tests (fast, pure Swift) run via:

```bash
swift test
./scripts/precheck.sh      # toolchain pins + build + test + lint + Periphery; local merge gate
```

ASR transcription quality has its own opt-in harness (SPEC §16). It needs the ~630 MB Parakeet model and a local corpus, so it is not part of `precheck`:

```bash
./scripts/fixture-say.sh                         # deterministic TTS smoke fixture
./scripts/fetch-testdata.sh                      # pull LibriSpeech dev-clean (user-driven)
JYST_ASR_TESTS=1 swift test --filter JystAsrQualityTests
```

The `jyst-headless` executable (`swift run jyst-headless --input call.wav --out out.txt`) drives the same pipeline without the menu bar — useful for scripting transcription or extending the harness.

## Contributing & Contact

* **Website:** [jyst.dev](https://jyst.dev)
* **Contact:** `hello@jyst.dev`
* **Contributing:** [CONTRIBUTING.md](CONTRIBUTING.md)
* **Specification:** [docs/SPEC.md](docs/SPEC.md)
* **License:** [MIT](LICENSE)
* **Third-Party Notices:** [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)

## Acknowledgments

Architectural inspiration from three open-source, MIT-licensed macOS meeting transcribers (no code copied verbatim):

* [`pasrom/meeting-transcriber`](https://github.com/pasrom/meeting-transcriber)
* [`r3dbars/transcripted`](https://github.com/r3dbars/transcripted)
* [`rokib16x/listnr`](https://github.com/rokib16x/listnr)
