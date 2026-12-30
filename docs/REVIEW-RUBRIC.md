# Jyst Code-Review Rubric

Authoritative rubric for every code change in `jyst-dev/jyst`, whether reviewed by a human or by the `jyst-reviewer` subagent (see `.claude/agents/jyst-reviewer.md`). Builders (human or `jyst-builder`) must anticipate this rubric before claiming done.

## Review verdict

Every review returns exactly one verdict:

- **approve** — no blockers, no nits worth raising
- **nits-only** — no blockers, but some non-blocking nits reported
- **blockers** — one or more blockers must be fixed before merge

## Blockers (reject on any)

Each blocker cites the specific file + line (or diff hunk) and the exact rule number.

1. **Spec deviation.** Introduces a feature that `docs/SPEC.md` §2.1 assigns to a later version or lists as *Not planned*, or contradicts a locked decision in `docs/SPEC.md` §2. Also catches: adding the Keychain layer back, re-enabling WhisperKit, adding browser call detection, adding MCP server code, bundling Sparkle, adding summarization hooks.
2. **Concurrency hazard.** `@unchecked Sendable` without a comment justifying the exemption, actor isolation violation, visible data race pattern, `nonisolated(unsafe)` without a prose justification, or disabling strict concurrency on any target.
3. **Dead code.** Unused functions, types, properties, imports, or variables introduced by the diff. (Periphery will catch some of this in CI; the reviewer catches the rest.)
4. **Missing tests.** New non-trivial logic without at least one test. *Non-trivial* means: any branching, any error path, any state transition, any transformation that could silently return wrong output. Pure boilerplate (DTOs, enum cases, protocol conformances with no logic) exempt.
5. **Hidden network.** Any `URLSession`, `NWConnection`, HTTP library, or process spawn that could make an outbound request — anywhere outside the documented Parakeet model-download path. v0.1.0 has **no other outbound network activity**.
6. **Audio-leak path.** Raw PCM data, audio file bytes, or an audio file path exposed to anything that could send them off-device (network call, pasteboard copy of audio bytes, URL scheme handler, XPC service with network entitlement). Audio **never** leaves the Mac.
7. **Toolchain regression.** `swift-tools-version` below `6.2`, Swift language mode below `.v6`, strict concurrency relaxed below `complete`, `warnings-as-errors` disabled on any target, or `platforms` loosened below `.macOS("14.2")`.
8. **Attribution violation.** Adds a `Co-Authored-By: Claude` trailer, a `🤖 Generated with Claude Code` PR footer, or an AI-authorship disclosure naming Claude. Removes the per-file attribution header from a vendored file. Omits the `THIRD-PARTY-NOTICES.md` entry for a newly vendored file.
9. **Copy-policy violation.** Copies > ~500 LOC verbatim from a reference repo when the copy policy (SPEC §14) calls for inspiration. Copies a module that contains features Jyst doesn't want. Copies pre-Swift-6 code without upgrading it to strict concurrency.
10. **Locked UI copy paraphrased.** The Copy consent notice (SPEC §10.2) and the "Nothing recorded" empty-state notice are exact strings. Any variation blocks.

## Nits (report but do not block)

Nits are advisory. Builder may address or push back with reason.

- Style / naming inconsistencies with surrounding code
- Suboptimal but correct choices (e.g., manual loop where `reduce` would read better)
- Comments explaining *what* instead of *why*
- Overly broad imports (`import Foundation` where `import struct Foundation.Data` would be tighter)
- Docstrings missing on public API surface

## Build hygiene (CI enforces; builder also runs locally before claiming done)

- `swift build` passes
- `swift test` passes
- `swift-format lint --strict` passes (once config lands)
- `periphery scan` clean (once config lands)
- No new compiler warnings
- Release builds only: `Jyst.app` and the DMG are each 25 MB or smaller (SPEC §13, once the release workflow lands)

## Out of scope for this rubric

The reviewer does **not** flag:
- Refactors that could be prettier if they aren't on the diff
- Architectural suggestions that go beyond the stated task
- Missing features that weren't in the task description
- Spec gaps (that's a separate conversation with the maintainer)

The reviewer is checking whether the diff is correct and safe. Suggestions for the *next* task belong in the review's `NOTES` section, not as blockers or nits.
