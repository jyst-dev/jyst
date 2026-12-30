# Contributing to Jyst

Thank you for your interest in **Jyst** (`jyst.dev`)!

Jyst is maintained with a strict focus on native macOS performance, simplicity, and low maintenance overhead. To keep the repository clean and high-signal, please read these guidelines before opening an issue or pull request.

---

## 1. Anti-Spam & Low-Effort PR Policy

* **No drive-by or automated AI PRs:** Pull requests generated blindly by bots or LLMs without thorough local testing on macOS will be closed immediately.
* **No cosmetic-only PRs:** Please do not submit PRs that only fix minor typos in comments, reformat code, or tweak badge spacing.
* **Open an Issue first:** Before writing code for a new feature or architectural change, open an Issue to confirm it aligns with Jyst's scope and UX philosophy.
* **Test by hand:** Confirm in the PR description that you have manually tested the audio/UI flow on Apple Silicon.
* **Disclose AI assistance (outside contributors):** If you used an AI coding agent to write your patch, briefly mention it in the PR description. This does not apply to the maintainer's own PRs.

---

## 2. Development Setup

* **Read the spec:** Product and architecture decisions live in [`docs/SPEC.md`](docs/SPEC.md).
* **Requirements:** Mac with Apple Silicon (M1+), macOS 14.2+, and Xcode 16+.
* **Planned layout:** SwiftPM package (`JystAudio`, `JystCore`, `JystMCP`, `jyst` CLI) with a thin Xcode app target; unit tests via `swift test`.
* **Keep dependencies minimal:** Do not introduce heavy third-party packages or background runtimes without prior approval. Record every adopted direct dependency (with verified license) in [`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md).
* **Test audio & permissions:** Any change touching `Core Audio Taps`, `AVAudioEngine`, or Keychain storage must be verified on real hardware (including AirPods/Bluetooth switching).
* **Re-trigger the Getting Started window** during testing by resetting the first-run flag before relaunch:
  ```bash
  defaults delete dev.jyst.Jyst onboardingCompleted
  ```
* **ASR-quality harness (opt-in, SPEC §16):** the quality gate for transcription accuracy is a separate test target. It is not in `scripts/precheck.sh` — it needs the ~630 MB Parakeet model and a corpus that is deliberately git-ignored.
  ```bash
  ./scripts/fixture-say.sh                         # TTS smoke fixture (any mac)
  # or
  ./scripts/fetch-testdata.sh                      # pull LibriSpeech dev-clean (user-driven)
  JYST_ASR_TESTS=1 swift test --filter JystAsrQualityTests
  ```
  The `jyst-headless` executable (`swift run jyst-headless --input call.wav --out out.txt`) drives the same pipeline directly, useful for ad-hoc transcription or for scripting the harness outside `swift test`.
* **Release pipeline:** v0.1.0 is built with a local script and is not notarized (`docs/SPEC.md` §13.1). Developer ID–signed, notarized builds come later (§13.2). Never commit signing certificates, notarization credentials, or Sparkle private keys.

---

## 3. Contributor License Agreement (Relicensing Rights)

By submitting a pull request or other contribution to this repository, you certify that:
1. You have the legal right to submit the contribution.
2. You grant the project maintainer (`jyst-dev`) a perpetual, worldwide, non-exclusive, irrevocable license to use, modify, distribute, and **relicense** your contribution under any open-source license (including transitioning from MIT to GNU GPLv3) or commercial license in future releases.

---

## Security & Legal Reports

Please do **not** open public issues for security vulnerabilities. Report them privately to `hello@jyst.dev`.
