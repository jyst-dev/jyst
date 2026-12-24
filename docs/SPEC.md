# Jyst — Product & Architecture Specification

## 1. Branding & Ecosystem
- **Domain:** `jyst.dev` (email: `hello@jyst.dev`)
- **Homebrew Cask:** `brew install --cask jyst-dev/tap/jyst`
- **License:** MIT

## 2. Lessons Learned from Open-Source Competitors (e.g., RecapAI/Recap)
- **Avoid heavy setup:** Users must download the `.dmg` / install via `brew` and click Record immediately.
- **Keychain first:** Never rely on environment variables or manual config files for API keys.
- **Modular audio layer:** Isolate Core Audio Taps and call-state detection into a clean, testable Swift module (`Sources/JystAudio/`).

## 3. Directory & File Conventions
- Default notes output: `~/Documents/Jyst/YYYY-MM-DD HH-mm - <Title>.md`
- Templates directory: `~/Library/Application Support/dev.jyst.Jyst/templates/`
- Vocabulary / glossary file: `~/Library/Application Support/dev.jyst.Jyst/vocabulary.json`
