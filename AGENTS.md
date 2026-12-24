# AGENTS.md — Jyst (`jyst.dev`)

## Project Identity
- **Product Name:** Jyst (lowercase: `jyst`, CLI/MCP binary: `jyst`)
- **GitHub Org & Repo:** `jyst-dev/jyst`
- **Website:** `https://jyst.dev`
- **Bundle Identifier:** `dev.jyst.Jyst`
- **Target Platform:** macOS (Apple Silicon, macOS 14.2+ for Core Audio Taps)
- **Tech Stack:** Native Swift 6 + SwiftUI (no Electron, no Python runtime dependencies, target app size ~20 MB)
- **Source of Truth:** `docs/SPEC.md` holds locked v0.1.0 decisions and conventions. Read it before implementation work.

## Core Product Philosophy & UX Guardrails
1. **Weightless Menu Bar App:** Lives quietly in the macOS Menu Bar. Aesthetic reference: Raycast, Shottr, CleanShot X.
2. **Progressive Disclosure:** Zero-config onboarding. Works out of the box without forcing users to install external servers (like Ollama) or edit Xcode schemes.
3. **No Bots, No Chat Spam:** Captures system audio + mic locally via Core Audio Taps. Never joins meetings as a bot and never auto-posts messages into meeting chats.
4. **Friendly & Positive Tone:** All UI copy must be calm, tactile, and non-aggressive (avoid words like *Kill, Cut, Stop-clutter, Overhear*).

## Locked v0.1.0 Decisions
- **Transcription:** Parakeet TDT 0.6B v3 (~630 MB) via FluidAudio (CoreML/ANE) default; WhisperKit large-v3-turbo (~1 GB) optional for 99+ languages. Auto-detect language per recording with English fallback. Models downloaded on first run. No native SpeechAnalyzer dependency (conflicts with macOS 14.2 minimum).
- **Diarization:** Sortformer (overlap-aware, FluidAudio) on Lane B only; known-speaker suggestions at ≥ 0.70 cosine similarity, always user-confirmed.
- **Summarization:** No bundled LLM. Ollama / LM Studio (optional), BYOK OpenAI / Anthropic / OpenRouter via macOS Keychain, or transcript-only. One recommended default cloud model per provider with editable model-ID override. Explicit confirmation before first cloud transcript send (exact copy in `docs/SPEC.md` §8.2).
- **Recording start:** Prompt to record when a supported call is detected; manual start always available. Off-by-default global Settings toggle for auto-record (still shows notification + indicator).
- **Tier-1 apps:** Zoom (native), Microsoft Teams (native), browser Google Meet/Zoom/Teams. Other apps = manual best-effort system-audio capture.
- **Dual auto-stop:** Call process/assertion end + silence timeout (60 s default, configurable).
- **Empty captures:** Save any capture with recognized speech regardless of length; if no speech is detected, delete audio and show “Nothing recorded” notice (no note written).
- **Audio retention:** Auto-delete raw audio after 7 days by default (configurable: forever / 7 / 30 days / immediately). Notes always kept.
- **UI surface:** Menu bar popover + Settings only (no library window in v0.1.0).
- **Code layout:** SwiftPM package (`JystAudio`, `JystCore`, `JystMCP`, `jyst` CLI) + thin Xcode app target; tests via `swift test`.
- **Note format & title:** YAML frontmatter + template-driven summary (action items, decisions) + timestamped speaker-labeled transcript. `<Title>` from concise summary title; fallback `<App> - <date/time>`, sanitized and de-duped with ` - 2`, ` - 3`, …
- **MCP:** Read-only stdio `jyst mcp` with `list_meetings`, `search_transcripts`, `get_meeting`.
- **Consent UX:** One-time first-run consent reminder card, persistent "Copy consent notice" button in menu (exact copy in `docs/SPEC.md` §10), visible menu bar recording indicator.
- **Releases & updates:** Sparkle 2 signed appcast; GitHub Actions builds, Developer ID signs app + CLI, notarizes/staples, publishes DMG, updates appcast and Homebrew cask.

## Key Features (v0.1.0 MVP Scope)
1. **Dual-Lane Audio Capture:** Native Core Audio Taps (`AudioHardwareCreateProcessTap`) for Lane B (system audio = `Others`) + `AVAudioEngine` for Lane A (mic = `You`), kept isolated as separate 16 kHz mono streams (never pre-mixed). Spool raw PCM to disk (`0600`) to avoid RAM bloat. AirPods HFP protection (default to built-in mic when Bluetooth output is active, override in Audio Settings). Per-channel TCC health checks with menu bar warnings.
2. **Call Detection & Dual Auto-Stop:** Tier-1 detection for Zoom/Teams (power assertions) and browser Meet/Zoom/Teams (opt-in mic-activity heuristics) without Screen Recording permission. Prompt to record (plus off-by-default auto-record toggle, with notification + indicator); auto-end when call process ends or silence timeout (60 s default) is reached. No-speech captures are discarded with a “Nothing recorded” notice.
3. **On-Device Transcription & Diarization:** Parakeet TDT 0.6B v3 default (FluidAudio), WhisperKit large-v3-turbo optional; language auto-detect with English fallback; independent ASR per lane; Sortformer diarization only on Lane B (`Speaker 1...N`); known-speaker suggestions at ≥ 0.70 cosine similarity (user-confirmed); customizable `vocabulary.json` glossary; local voice embeddings stored locally.
4. **Hybrid AI Engine:** Optional local summarization (Ollama / LM Studio), optional BYOK (OpenAI, Anthropic, OpenRouter) with keys stored strictly in **macOS Keychain**, or transcript-only. One recommended default cloud model per provider with editable override. Explicit confirmation before the first cloud transcript send (`docs/SPEC.md` §8.2). No bundled local LLM runtime.
5. **Markdown & Custom Templates:** Saves clean `.md` notes to `~/Documents/Jyst` (user-configurable, e.g., Obsidian vault) with YAML frontmatter (`date`, `start`, `duration_minutes`, `app`, `speakers`, `language`), template variables, summary-derived title with `<App> - <date/time>` fallback, collision-safe filenames, and default 7-day audio retention.
6. **Built-in MCP Server:** Local stdio read-only MCP server (`jyst mcp`) exposing `list_meetings`, `search_transcripts`, and `get_meeting` to Claude Desktop, OpenCode, and Cursor. Never exposes or deletes audio.
7. **Release Pipeline:** Sparkle 2 signed appcast; GitHub Actions builds, Developer ID signs app + CLI, notarizes/staples, publishes DMG, updates appcast and Homebrew cask. Signing secrets live only in GitHub Actions secrets.

## Legal & Privacy Defaults
- Include a subtle consent reminder during first-run onboarding (*"Please ensure you have permission from all participants before recording"*).
- One-click **"Copy consent notice"** button in the menu/privacy settings (no OAuth integrations) copies exactly: *"Hi — I'm recording this meeting with Jyst (jyst.dev) so we can share accurate notes. The audio stays on my Mac. Please let me know if you'd prefer I don't record."*
- Outbound network only for model weight downloads or explicitly configured/confirmed cloud summarization. Show the one-time per-provider confirmation copy defined in `docs/SPEC.md` §8.2 before the first cloud transcript send. Raw audio never leaves the Mac.

## Local Context (Git-ignored)
- Before proposing architecture or audio/ML implementations, check `.local/research/competitors.md` and `.local/ideas-backlog.md` for reference patterns and private product notes. Never copy third-party code directly without verifying MIT license compatibility and attribution requirements.
- Keep `THIRD-PARTY-NOTICES.md` populated with every direct dependency and downloaded model license, and keep the README Acknowledgments section up to date before public release. `LICENSE` (MIT) is present at the repo root.
