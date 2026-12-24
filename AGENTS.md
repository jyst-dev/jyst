# AGENTS.md — Jyst (`jyst.dev`)

## Project Identity
- **Product Name:** Jyst (lowercase: `jyst`, CLI/MCP binary: `jyst`)
- **GitHub Org & Repo:** `jyst-dev/jyst`
- **Website:** `https://jyst.dev`
- **Bundle Identifier:** `dev.jyst.Jyst`
- **Target Platform:** macOS (Apple Silicon, macOS 14.2+ for Core Audio Taps)
- **Tech Stack:** Native Swift 6 + SwiftUI (no Electron, no Python runtime dependencies, target app size ~20 MB)

## Core Product Philosophy & UX Guardrails
1. **Weightless Menu Bar App:** Lives quietly in the macOS Menu Bar. Aesthetic reference: Raycast, Shottr, CleanShot X.
2. **Progressive Disclosure:** Zero-config onboarding. Works out of the box without forcing users to install external servers (like Ollama) or edit Xcode schemes.
3. **No Bots, No Chat Spam:** Captures system audio + mic locally via Core Audio Taps. Never joins meetings as a bot and never auto-posts messages into meeting chats.
4. **Friendly & Positive Tone:** All UI copy must be calm, tactile, and non-aggressive (avoid words like *Kill, Cut, Stop-clutter, Overhear*).

## Key Features (MVP Scope)
1. **System + Mic Audio Capture:** Native Core Audio Taps (`AudioHardwareCreateProcessTap`) + `AVAudioEngine` mic capture mixed cleanly.
2. **Dual Auto-Stop:** Automatically ends recording when (a) the active call process/audio stream terminates OR (b) prolonged silence threshold is reached.
3. **Hybrid AI Engine:**
   - Local on-device inference on Apple Silicon (e.g., WhisperKit / MLX / native Speech).
   - Optional BYOK (OpenAI, Anthropic, OpenRouter) with API keys stored strictly in **macOS Keychain**.
4. **Markdown & Custom Templates:** Saves clean `.md` notes to `~/Documents/Jyst` (user-configurable, e.g., Obsidian vault) using customizable templates and custom vocabulary/dictionaries.
5. **Built-in MCP Server:** Local stdio MCP server (`jyst mcp`) exposing meeting transcripts, summaries, and search to Claude Desktop, OpenCode, and LLM Wikis.

## Legal & Privacy Defaults
- Include a subtle consent reminder during first-run onboarding (*"Please ensure you have permission from all participants before recording"*).
- Optional one-click **"Copy consent notice"** button in the menu/privacy settings (copies a polite notice to clipboard without OAuth integrations).

## Local Context (Git-ignored)
- Before proposing architecture or audio/ML implementations, check `.local/research/competitors.md` and `.local/ideas-backlog.md` for reference patterns and private product notes. Never copy third-party code directly without verifying MIT license compatibility and attribution requirements.
