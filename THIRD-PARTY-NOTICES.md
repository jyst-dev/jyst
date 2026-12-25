# Third-Party Notices

Jyst itself is licensed under the [MIT License](LICENSE).

This file lists direct code dependencies and vendored code and their licenses. **Keep it in sync whenever a Swift package dependency is added or removed, or when vendored code is added, updated, or re-pinned** (inspect the resolved package's `LICENSE` file and record the exact license and version/commit before merging). If a dependency is already covered by its own license file in the built app bundle, link it here as well.

---

## Direct Swift Package Dependencies

| Package | Repository | Version / Pinning | License | Used In |
| --- | --- | --- | --- | --- |
| *None yet* | — | — | — | — |

### Planned / Candidate Dependencies (not yet added — verify license before adoption)

| Package | Repository | Planned Use | License |
| --- | --- | --- | --- |
| FluidAudio | `FluidInference/FluidAudio` | Parakeet TDT v3 ASR, speaker diarization | Verify before adding |
| WhisperKit | `argmaxinc/WhisperKit` | Optional multilingual ASR | Verify before adding |

---

## Vendored Code

Code copied into this repository under the reference-repo copy policy (`docs/SPEC.md` §14.1). Every vendored source file also carries a per-file `// Vendored from …` or `// Adapted from …` header; those headers are the authoritative per-file attribution.

### `Packages/AudioTap/`

- **Upstream:** [`pasrom/meeting-transcriber`](https://github.com/pasrom/meeting-transcriber)
- **Upstream path:** `tools/audiotap/`
- **Commit vendored:** `f615fa3dc15072160af5b3e510afa9eb1a653430` (HEAD at time of vendoring)
- **License:** MIT (© 2025 pasrom). Full license text at `Packages/AudioTap/LICENSE`.
- **Modifications:** One file (`Packages/AudioTap/Package.swift`) is adapted rather than vendored verbatim:
  - Platforms floor raised from `.macOS(.v14)` to `.macOS("14.2")` so SPEC §2 holds even for a direct `swift build` inside the subpackage (`CATapDescription` / `AudioHardwareCreateProcessTap` need 14.2).
  - `swiftLanguageModes: [.v6]` stated explicitly, matching the root package.
  - `warn-long-function-bodies` / `warn-long-expression-type-checking` raised from 300 ms to 1000 ms so an unrelated slow type-check on a busy developer machine does not fail `scripts/precheck.sh`. Upstream's own app manifest already uses 1000 ms; only their internal CI build uses 300 ms.
  - Other 222 vendored files are verbatim copies. Any future per-file edit must flip that file's header from `// Vendored from …` to `// Adapted from …` and the edit must be listed here.
- **Used in:** `JystAudio` consumes the `AudioTapLib` product for Core Audio Taps plumbing (CATapDescription, process-tap wiring, mic IO proc, RT-safe ring buffer, silent-track watchdog) that powers Lane B (system/app audio).

---

## Architectural Inspiration (no code copied)

The following MIT-licensed projects informed Jyst's architecture; no source code is copied verbatim beyond what is already called out under "Vendored Code" above:

* [`pasrom/meeting-transcriber`](https://github.com/pasrom/meeting-transcriber) — MIT (also partially vendored; see above)
* [`r3dbars/transcripted`](https://github.com/r3dbars/transcripted) — MIT
* [`rokib16x/listnr`](https://github.com/rokib16x/listnr) — MIT

---

## Downloaded Model Weights

Speech/diarization model weights downloaded at runtime may carry their own licenses separate from Jyst and from the inference libraries. Record each downloaded model and its license here before public release.
