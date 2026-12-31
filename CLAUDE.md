# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository State

**Scaffold landed, no audio code yet.** The SwiftPM manifest with `JystAudio` / `JystCore` libraries, the `Packages/AudioTap/` vendored subpackage (SPEC §5), and the thin `JystApp` Xcode target all exist. `swift build`, `swift test`, and `xcodebuild -scheme JystApp build` are all green. The tray shows an idle popover; audio capture, transcription, and the full state machine arrive with later PRs.

Before proposing or writing implementation work, read:

1. `docs/SPEC.md` — the source of truth for locked v0.1.0 product and architecture decisions.
2. `AGENTS.md` — agent-facing guardrails and condensed decision summary.
3. `.local/research/competitors.md` and `.local/ideas-backlog.md` — private reference patterns and product notes (git-ignored).

When `docs/SPEC.md` and `AGENTS.md` conflict, `docs/SPEC.md` wins. If either conflicts with a user instruction in the current session, surface the conflict — do not silently diverge from the spec.

`docs/SPEC.md` §2.1 assigns every feature to a version. Features assigned to v0.2.0 or v0.3.0 are intentionally out of v0.1.0 scope. The product vision retains them; they do not move to an earlier version without explicit user approval. Do not build anything listed as *Not planned*.

## Worktrees

Several agents work on Jyst at the same time, so make every change in its own git worktree. Keep the main checkout on `main` and do not switch branches there: that changes the files under every other session.

```bash
# From the main checkout
git fetch origin
git worktree add -b <branch> .claude/worktrees/<name> origin/main

# After the PR is merged
git worktree remove .claude/worktrees/<name>   # refuses if there is uncommitted work
git branch -D <branch>                         # squash merges need -D; check the PR is merged first
```

- **Build output is separate.** Each worktree has its own `.build` and Xcode DerivedData, so the first build is slower.
- **Run one Jyst at a time.** Every build has the bundle id `dev.jyst.Jyst`, and two running copies both prompt for the same call. Check which one is running before you test, and do not quit a copy that another session started without asking the user.
- **`.local/` exists only in the main checkout,** because it is git-ignored. Read it from there.

## Toolchain Commands

```bash
swift build                             # build the SwiftPM package
swift test                              # run unit tests for JystAudio / JystCore
swift test --filter <TestName>          # run a single test by its @Test function name

# Formatting — config lives in .swift-format (4-space, 100-char line length)
swift format lint --strict -r Sources Tests Package.swift   # CI gate
swift format format -i -r Sources Tests Package.swift       # rewrite in place
```

**Pre-commit hook (opt-in).** `.githooks/pre-commit` runs `swift format lint --strict` on staged Swift files. It is **not** installed automatically; enable it once per clone:

```bash
git config core.hooksPath .githooks
```

The hook is lint-only — it never rewrites files. CI is the authoritative gate; the hook is a convenience for catching failures locally.

The macOS menu bar app (`JystApp`, bundle id `dev.jyst.Jyst`) builds through a thin Xcode target that depends on the SwiftPM package; `swift build` alone will not produce the `.app`.

```bash
open JystApp.xcodeproj                                       # work in Xcode
xcodebuild -project JystApp.xcodeproj -scheme JystApp \
    -configuration Debug -destination 'platform=macOS,arch=arm64' \
    -skipPackageUpdates build                                # CLI build
```

The project references the root `Package.swift` as a local Swift package (`XCLocalSwiftPackageReference`), so Xcode and `swift build` always see the same `JystAudio` + `JystCore` sources. `Sources/JystApp/` is intentionally not declared as a SwiftPM target — compile errors there are caught by `xcodebuild`, not by `scripts/precheck.sh`. Run the Xcode build yourself after any change under `Sources/JystApp/`. `scripts/precheck.sh` also parses the project-level `JystApp.xcodeproj/project.pbxproj` build settings and enforces SPEC §2 pins there (SWIFT_VERSION, SWIFT_STRICT_CONCURRENCY, SWIFT_TREAT_WARNINGS_AS_ERRORS, MACOSX_DEPLOYMENT_TARGET, ARCHS); keep the two project-level configs (`100000000000000000000003` Debug, `100000000000000000000004` Release) as the single source of truth for these values.

**Debug signing is ad-hoc.** `CODE_SIGN_IDENTITY = "-"` with `ENABLE_HARDENED_RUNTIME = YES` lets the app build and run locally without a Developer ID. Trade-off: ad-hoc signatures change every rebuild, and macOS keys TCC (Microphone, System Audio Recording) on the signing identity, so from PR 2 onward a fresh incremental build will re-prompt for permissions. A real Developer ID comes only with the unscheduled signed release (SPEC §13.2), which needs the paid Apple Developer Program: do not propose or start it until the user decides. Until then, accept the re-prompts or run the same build twice.

**`project.pbxproj` object IDs are hand-rolled sequential UUIDs** (`100000000000000000000001` and up) rather than Xcode's usual 24-hex randoms. Xcode preserves these on edit, but if two branches both add a new file to `JystApp` through the Xcode UI they will each pick the next integer and conflict on the identifier lines. Workflow: add new files on one branch at a time, OR regenerate the project through Xcode once so new objects pick up random IDs.

**Requirements** (for anyone actually building): Apple Silicon Mac, macOS 14.2+, Xcode 16+. The macOS 14.2 minimum is load-bearing — Core Audio Taps (`CATapDescription`, `AudioHardwareCreateProcessTap`) are unavailable on earlier versions.

## Architecture — Big Picture

Jyst is a local-first macOS menu bar app that captures meeting audio via Core Audio Taps, transcribes on-device, and writes Markdown notes. The architectural shape worth internalizing:

- **One use case, done well.** v0.1.0 records a native Zoom or Teams call and produces a clean, speaker-labeled Markdown transcript. Nothing else. Scope creep is the single biggest risk — both reference repos (`pasrom/meeting-transcriber`, `r3dbars/transcripted`) grew to 200k+ LOC chasing feature parity. Resist.
- **Two audio lanes, never pre-mixed.** Lane A (microphone, labeled `You`) via `AVAudioEngine`. Lane B (system/app audio, labeled `Others`) via a Core Audio Tap targeting the detected call process. Both 16 kHz mono; transcribed independently. Mixing before ASR causes hallucination on overlapping speech. Diarization (Sortformer via FluidAudio) runs on Lane B only — Lane A is always `You`. Speakers are labeled `Speaker 1..N`; no auto-suggestions in v0.1.0.
- **Spool to disk, not RAM.** Raw PCM is streamed to files with `0600` permissions in `~/Library/Application Support/dev.jyst.Jyst/audio/`. Holding a session in memory is a ~460 MB/hour hazard and is disallowed.
- **No Screen Recording permission. No Accessibility permission.** Call detection uses macOS power assertions (`IOPMCopyAssertionsByProcess`) for native Zoom and Teams. Only Microphone + System Audio Recording permissions are requested.
- **Dual auto-stop.** A session ends when the call process/assertion ends OR after a configurable silence timeout (60 s default). Silence is measured per-channel so a broken-but-granted TCC permission on one lane does not mask an active call.

### Module boundaries (`Sources/`)

```
JystAudio   Core Audio Taps (via Packages/AudioTap), AVAudioEngine mic, call detection, silence detector, TCC health, AirPods HFP default
JystCore    Recording orchestration, storage, Markdown templates
JystApp     SwiftUI menu bar app (thin Xcode target that depends on the SwiftPM package)
```

```
Packages/
  AudioTap/   Vendored from pasrom/meeting-transcriber (MIT) — path-local SwiftPM subpackage
```

CLI (`jyst`) and MCP server (`JystMCP`) return with v0.3.0.

Keep `JystAudio` free of UI and summarization concerns. It's the module most likely to need isolated hardware-level testing.

## Hard Constraints (don't violate without explicit user sign-off)

- **No virtual audio drivers, no Screen Recording permission, no Accessibility permission.** Core Audio Taps only.
- **Never pre-mix Lane A and Lane B before ASR.**
- **No bundled LLM runtime.** ~20 MB app-size target depends on this; model weights download when the user asks, during first run or later.
- **No HuggingFace token requirement** for any model.
- **Raw audio never leaves the Mac.** v0.1.0 has no outbound network beyond the Parakeet model download.
- **UI tone:** calm, tactile, non-aggressive. Avoid *Kill, Cut, Stop-clutter, Overhear* in copy.
- **Exact UI copy is locked** for the Copy consent notice (`docs/SPEC.md` §10.2) and the "Nothing recorded" empty-state notice. Do not paraphrase.

## Swift Toolchain Pinning

Match `docs/SPEC.md` §2:
- `swift-tools-version: 6.2`
- `swiftLanguageModes: [.v6]`
- `.treatAllWarnings(as: .error)` per target
- `platforms: [.macOS("14.2")]`
- Strict concurrency complete

### Local pre-PR checks (there is no GitHub Actions gate)

Jyst does not run CI in GitHub Actions. GitHub-hosted macOS arm64 runners regularly fail to acquire a runner within the queue window — build, test, and lint all coin-flipped on any given day, with no code defect involved. The merge gate is instead a single local script, `scripts/precheck.sh`, that must pass before a PR is opened and again on each revision that touches Swift code:

```bash
./scripts/precheck.sh     # SPEC §2 pins → build → test → format lint → Periphery
```

First-time setup (once per machine):

```bash
brew install periphery
```

The first step is a toolchain pin check: it parses `swift package dump-package` and asserts the SPEC §2 pins exactly — tools-version `6.2.0`, `platforms: [.macOS("14.2")]`, `swiftLanguageModes: [.v6]`, and `.treatAllWarnings(as: .error)` applied in every target's `swiftSettings`. Swift 6 language mode is what makes strict concurrency complete; the pin check guards against silent Package.swift downgrades.

**Periphery is on borrowed time.** Upstream `peripheryapp/periphery` is archived; the Homebrew formula is deprecated and scheduled for removal on 2027-08-12. Before then: fork, switch to a maintained swift-syntax-based successor, or drop the dead-code gate. `.periphery.yml` carries the same deadline in a comment. Periphery 3.8.0 also has an open exit-code bug — `periphery scan` returns 0 even when findings exist, so `scripts/precheck.sh` parses the JSON output to decide; pin to 3.8.x and eyeball the parsing check after any `brew upgrade periphery`.

When Jyst picks up an external contributor, revisit the whole local-gate decision (either self-host a Mac mini runner or pay for `macos-14-xlarge`).

## Copy Policy for Reference Repos

Three MIT-licensed repos inform the architecture: `pasrom/meeting-transcriber` (© 2025 pasrom), `r3dbars/transcripted` (© 2026 r3dbars), `rokib16x/listnr` (© 2026 Rokibul Hasan). Full policy in `docs/SPEC.md` §14.

- **Lightweight self-contained utilities** (< ~500 LOC, no Jyst-specific coupling, Swift 6-ready, nothing to strip) may be copied verbatim with a per-file attribution header (`// Vendored from <org>/<repo>@<short-sha> (MIT, © <year> <holder>).` or `// Adapted from ...` if modified) and a `THIRD-PARTY-NOTICES.md` entry including the upstream commit SHA.
- **Feature-adjacent or opinionated modules** are inspiration only — adapt the approach but write our own implementation, credited in README Acknowledgments.

Before adopting any Swift package dependency or downloaded model, verify its license directly from the upstream `LICENSE` file and add it to `THIRD-PARTY-NOTICES.md` in the same PR.

## Contributing Policy (affects how you draft PRs)

`CONTRIBUTING.md` has three agent-relevant rules:

- **Manual testing:** confirm in the PR description that the audio/UI flow was manually tested on Apple Silicon. Do not claim hardware testing you did not perform.
- **AI disclosure is for outside contributors only.** Add it when drafting a PR for one of them. Leave it out of the maintainer's own PRs and commits.
- **Open an Issue before writing code** for new features or architectural changes — the repo rejects drive-by PRs.

Contributions are accepted under a CLA that grants `jyst-dev` relicensing rights (MIT → GPLv3 or commercial). Flag this to the user if they ask you to add a contribution from an external author. Vendored MIT code from the reference repos is *not* bound by our CLA — upstream contributors never signed it; their code stays MIT.

## Code Review

Jyst uses Claude Code's built-in `/code-review` skill for AI review, anchored on the authoritative rubric in `docs/REVIEW-RUBRIC.md`. Human reviewers apply the same rubric.

- **Review a diff / branch / PR:** `/code-review high` (or `xhigh` for a thorough local pass; `ultra` launches the multi-agent cloud review on a large change). Returns a prioritized list of blockers and nits grounded in the rubric and this file's rules.
- **Apply findings:** `/code-review high --fix` applies reviewer-suggested edits to the working tree.
- **Post inline PR comments:** `/code-review high --comment <PR#>`.
- **Rubric:** `docs/REVIEW-RUBRIC.md` — ten blocker rules + nit list + build-hygiene gates. Keep it current; both humans and `/code-review` depend on it.

Implementation itself happens in a normal Claude Code session, guided by `docs/SPEC.md`, `AGENTS.md`, and this file. The standard loop is: user prompts → Claude implements → `/code-review` → fix blockers → user opens PR.
