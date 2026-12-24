# Jyst (`jyst.dev`)

**Weightless, local-first AI meeting recorder and note-taker for macOS.**  
Captures system audio and your microphone natively via Core Audio Taps, transcribes on Apple Silicon, and saves clean Markdown notes directly to your Mac—**no meeting bots, no cloud uploads, no account required.**

[![License: MIT](https://shields.io)](LICENSE)
[![Platform: macOS 14.2+](https://shields.io)](https://jyst.dev)
[![Status: Work in Progress](https://shields.io)](#roadmap)

---

## Why Jyst?

Most AI meeting tools either send a visible bot into your call or stream every word of your private conversations to third-party servers. **Jyst** lives quietly in your macOS Menu Bar, captures audio locally at the OS level, and turns calls into plain Markdown files you own forever.

* **No Bots, No Chat Spam:** Records Zoom, Google Meet, Microsoft Teams, Slack Huddles, and FaceTime silently via native macOS **Core Audio Taps**—nothing joins your call or posts intrusive messages in chat.
* **Dual Auto-Stop:** Automatically finishes recording when the call ends or when prolonged silence is detected, so you never end up with a 6-hour empty file.
* **Isolated Audio Lanes:** Keeps your microphone (`You`) and system audio (`Others`) on separate tracks before transcription for clean speaker separation.
* **Local-First AI + BYOK:** Runs speech-to-text locally on Apple Silicon (Neural Engine / CoreML). For summaries, choose a local model (Ollama / LM Studio) or bring your own API key (OpenAI, Anthropic, OpenRouter) stored strictly in **macOS Keychain**.
* **Plain Markdown & MCP Ready:** Saves structured `.md` files straight to `~/Documents/Jyst` (or your Obsidian vault) using customizable templates, and ships with a local read-only **MCP server** (`jyst mcp`) for Claude Desktop, OpenCode, and Cursor.

---

## Installation

> **Note:** Jyst is currently in active pre-release development (`v0.1.0` coming soon).

### Homebrew (Planned)
```bash
brew install --cask jyst-dev/tap/jyst
```

### Requirements
* Mac with Apple Silicon (M1 or newer)
* macOS 14.2 (Sonoma) or later

---

## Roadmap (`v0.1.0` MVP)

* [ ] Native SwiftUI Menu Bar app (`dev.jyst.Jyst`)
* [ ] Dual-lane audio capture (`Core Audio Taps` + `AVAudioEngine` with AirPods HFP protection)
* [ ] Dual Auto-Stop detector (call process state + silence timeout)
* [ ] On-device transcription & speaker diarization
* [ ] Customizable Markdown templates & macOS Keychain BYOK integration
* [ ] Local read-only MCP stdio server (`jyst mcp`)

---

## Privacy & Legal Notice

* **100% Local Audio:** Your raw audio never leaves your Mac. Outbound network requests occur only when downloading open-source model weights or when you explicitly configure a cloud LLM provider for text summarization.
* **Recording Consent:** Jyst is a local recording utility. Depending on your jurisdiction (such as two-party/all-party consent states or GDPR regions), recording a conversation without the consent of all participants may be restricted or illegal. **You are responsible for complying with applicable local laws and informing participants when required.**

---

## Contributing & Contact

* **Website:** [jyst.dev](https://jyst.dev)
* **Contact:** `hello@jyst.dev`
* **License:** [MIT](LICENSE)
