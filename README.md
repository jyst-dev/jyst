# Jyst (`jyst.dev`)

**Weightless, local-first AI meeting recorder and note-taker for macOS.**  
Captures system audio and your microphone natively via Core Audio Taps, transcribes on Apple Silicon, and saves clean Markdown notes directly to your Mac—**no meeting bots, no cloud uploads by default, no account required.**

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Platform: macOS 14.2+](https://img.shields.io/badge/platform-macOS%2014.2%2B-lightgrey.svg)](https://jyst.dev)
[![Status: Pre-release](https://img.shields.io/badge/status-pre--release-orange.svg)](#roadmap)

---

## Why Jyst?

Most AI meeting tools either send a visible bot into your call or stream every word of your private conversations to third-party servers. **Jyst** lives quietly in your macOS Menu Bar, captures audio locally at the OS level, and turns calls into plain Markdown files you own forever.

* **No Bots, No Chat Spam:** Records via native macOS **Core Audio Taps**—nothing joins your call or posts messages in chat. v0.1.0 detects **Zoom, Microsoft Teams, and browser Google Meet/Zoom/Teams** calls, then prompts you to record (with an off-by-default auto-record toggle in Settings). Other apps can be recorded manually through system audio capture.
* **Dual Auto-Stop:** Automatically finishes recording when the call ends or after **60 seconds of silence** (configurable), so you never end up with a 6-hour empty file. Captures with no recognized speech are discarded with a brief "Nothing recorded" notice.
* **Isolated Audio Lanes:** Keeps your microphone (`You`) and system audio (`Others`) on separate tracks before transcription for clean speaker separation. Only the system-audio lane is diarized (`Speaker 1...N`) using overlap-aware Sortformer; known speakers are suggested at ≥ 0.70 cosine similarity and always require confirmation.
* **Local-First Transcription + BYOK Summaries:** Transcribes on-device with **Parakeet TDT 0.6B v3** by default (FluidAudio, CoreML/Neural Engine), with **WhisperKit large-v3-turbo** selectable for broader language coverage; language is auto-detected with English fallback. For summaries, there is no bundled LLM: use a local model via **Ollama / LM Studio**, bring your own API key (**OpenAI, Anthropic, OpenRouter**) stored strictly in **macOS Keychain**, or save the transcript only. Cloud summarization requires an explicit per-provider confirmation before the first transcript is sent.
* **Plain Markdown & MCP Ready:** Saves structured `.md` files straight to `~/Documents/Jyst` (or your Obsidian vault) with YAML frontmatter, summary-derived titles (with deterministic fallback), timestamped transcripts, and customizable templates. Raw audio is deleted after **7 days** by default (configurable; notes are always kept). Ships with a local read-only **MCP stdio server** (`jyst mcp`) exposing `list_meetings`, `search_transcripts`, and `get_meeting` to Claude Desktop, OpenCode, and Cursor.
* **Permissions You Can Trust:** Requires Microphone and System Audio Recording permissions—no Screen Recording permission. Live TCC health checks warn if a lane goes silent due to stale permissions, and AirPods users default to the built-in mic to avoid low-quality Bluetooth HFP mode.
* **Signed Updates:** Developer ID–signed, notarized builds distributed via Homebrew cask and DMG, with Sparkle 2 auto-updates via a signed appcast.

---

## Installation

> **Note:** Jyst is currently in active pre-release development (`v0.1.0` coming soon). This repository currently contains product documentation; see [`docs/SPEC.md`](docs/SPEC.md) for locked v0.1.0 decisions.

### Homebrew (Planned)
```bash
brew install --cask jyst-dev/tap/jyst
```

### Requirements
* Mac with Apple Silicon (M1 or newer)
* macOS 14.2 (Sonoma) or later
* Network access on first run to download speech-model weights

---

## Roadmap (`v0.1.0` MVP)

* [ ] Native SwiftUI Menu Bar app (`dev.jyst.Jyst`) — menu bar popover + Settings
* [ ] Dual-lane audio capture (`Core Audio Taps` + `AVAudioEngine` with AirPods HFP protection)
* [ ] Call detection for Zoom, Teams, and browser Meet/Zoom/Teams with prompt-to-record
* [ ] Dual Auto-Stop detector (call process/assertion end + 60 s silence timeout) & no-speech discard
* [ ] On-device transcription (Parakeet TDT 0.6B v3 default, WhisperKit large-v3-turbo optional) & Sortformer diarization
* [ ] Summaries via Ollama/LM Studio or BYOK Keychain providers (or transcript-only), with default cloud models + one-time cloud-send confirmation
* [ ] Customizable Markdown templates, YAML frontmatter, summary-derived titles & 7-day default audio retention
* [ ] Local read-only MCP stdio server (`jyst mcp`)
* [ ] Notarized DMG, Homebrew cask, and Sparkle 2 auto-updates via GitHub Actions

---

## Privacy & Legal Notice

* **100% Local Audio:** Your raw audio never leaves your Mac. Recordings are spooled to disk locally and deleted after 7 days by default (configurable: keep forever, 7/30 days, or delete immediately)—your Markdown notes are always kept.
* **No Silent Cloud Uploads:** Outbound network requests happen only when downloading open-source model weights or when you explicitly configure and confirm a cloud LLM provider for text summarization. Only transcript text is sent, never audio.
* **Consent & Defaults:** Jyst shows a consent reminder during first-run onboarding, keeps a one-click **Copy consent notice** button in the menu, and displays a clear indicator while recording. Cloud summarization shows a one-time per-provider confirmation before sending any transcript text. Depending on your jurisdiction (such as two-party/all-party consent states or GDPR regions), recording a conversation without the consent of all participants may be restricted or illegal. **You are responsible for complying with applicable local laws and informing participants when required.**

---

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
