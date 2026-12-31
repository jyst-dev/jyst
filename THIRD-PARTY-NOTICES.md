# Third-Party Notices

Jyst itself is licensed under the [MIT License](LICENSE).

This file lists direct code dependencies and vendored code and their licenses. **Keep it in sync whenever a Swift package dependency is added or removed, or when vendored code is added, updated, or re-pinned** (inspect the resolved package's `LICENSE` file and record the exact license and version/commit before merging). If a dependency is already covered by its own license file in the built app bundle, link it here as well.

---

## Direct Swift Package Dependencies

| Package | Repository | Version / Pinning | License | Used In |
| --- | --- | --- | --- | --- |
| FluidAudio | [`FluidInference/FluidAudio`](https://github.com/FluidInference/FluidAudio) | `from: "0.17.7"`, traits: `["Diarizer"]` | Apache-2.0 | `JystTranscription` — Parakeet TDT v3 ASR (CoreML) and offline Sortformer v2.1 diarization (CoreML) |

Apache-2.0 attribution for FluidAudio is satisfied by its `LICENSE` file bundled inside the resolved package checkout and by this notice.

### Planned / Candidate Dependencies (not yet added — verify license before adoption)

| Package | Repository | Planned Use | License |
| --- | --- | --- | --- |
| WhisperKit | `argmaxinc/WhisperKit` | Optional multilingual ASR | Verify before adding |

---

## Vendored Code

Code copied into this repository under the reference-repo copy policy (`docs/SPEC.md` §14.1). Every vendored source file also carries a per-file `// Vendored from …` or `// Adapted from …` header; those headers are the authoritative per-file attribution.

### `Packages/AudioTap/`

- **Upstream:** [`pasrom/meeting-transcriber`](https://github.com/pasrom/meeting-transcriber)
- **Upstream path:** `tools/audiotap/`
- **Commit vendored:** `f615fa3dc15072160af5b3e510afa9eb1a653430` (HEAD at time of vendoring)
- **License:** MIT (© 2025 pasrom). Full license text at `Packages/AudioTap/LICENSE`.
- **Modifications:** Seven files are adapted rather than vendored verbatim, and four are ours.

  `Packages/AudioTap/Package.swift`:
  - Platforms floor raised from `.macOS(.v14)` to `.macOS("14.2")` so SPEC §2 holds even for a direct `swift build` inside the subpackage (`CATapDescription` / `AudioHardwareCreateProcessTap` need 14.2).
  - `swiftLanguageModes: [.v6]` stated explicitly, matching the root package.
  - `warn-long-function-bodies` / `warn-long-expression-type-checking` raised from 300 ms to 1000 ms so an unrelated slow type-check on a busy developer machine does not fail `scripts/precheck.sh`. Upstream's own app manifest already uses 1000 ms; only their internal CI build uses 300 ms.

  `Sources/LiveAudioBuffer.swift`, `Sources/MicCaptureHandler.swift`, and `Sources/MicCaptureHandler+Mute.swift`:
  - The microphone's live sink also receives `recordedAt`, the time the audio was recorded. `hostTime` is only the time it was delivered, which cannot tell a gap in the audio from a late delivery. `MicRecorder` needs the difference to keep Lane A in step (#70).

  `Sources/MicCaptureHandler.swift`, `Sources/MicCaptureHandler+Restart.swift`, and `Sources/MicCaptureHandler+FirstStart.swift`:
  - While no configured microphone is in use, the app can name the one to record from (`automaticInputDeviceUID`). It is asked at every start and restart, and when the default input, the default output or the list of devices changes. Upstream always takes the system default input, which puts AirPods that connect mid-recording in call mode (#75).

  `Sources/AppAudioCapture+Resampling.swift`:
  - `beginTrack` starts the app track when the recording starts instead of at the app's first sound. Upstream reports the difference as `micDelay` through `AudioCaptureSession`, which Jyst does not use (#66).
  - A gap can be any length, because the tap delivers nothing while the app is silent. Upstream ignores gaps over 600 s. Gaps over 1 s are skipped over in the file instead of written, so a long one does not hold up the audio after it.

  `Sources/MicCaptureHandler+AutomaticInput.swift`, `Tests/MicRecordedAtTests.swift`, `Tests/AppTrackStartTests.swift`, and `Tests/MicAutomaticInputTests.swift` are not from upstream: they are Jyst's code and tests for these changes.

  The other 216 vendored files are verbatim copies. Any future per-file edit must flip that file's header from `// Vendored from …` to `// Adapted from …` and the edit must be listed here.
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

| Model | Source | Downloaded To | License |
| --- | --- | --- | --- |
| Parakeet TDT 0.6B v3 (CoreML) | [`FluidInference/parakeet-tdt-0.6b-v3-coreml`](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml) | FluidAudio-managed cache under `~/Library/Application Support/FluidAudio/Models/` | Verify from HF model card before public release |
| Sortformer offline v2.1 (CoreML) | [`FluidInference/diar-streaming-sortformer-coreml`](https://huggingface.co/FluidInference/diar-streaming-sortformer-coreml) (bundle `fp16/SortformerOffline_v2.1.mlmodelc`) | FluidAudio-managed cache under `~/Library/Application Support/FluidAudio/Models/diar-streaming-sortformer-coreml/` | Sortformer is derived from NVIDIA NeMo; verify both the HF model card and the upstream NeMo license before public release |
