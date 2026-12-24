# Third-Party Notices

Jyst itself is licensed under the [MIT License](LICENSE).

This file lists direct code dependencies and their licenses. **Keep it in sync whenever a Swift package dependency is added or removed** (inspect the resolved package's `LICENSE` file and record the exact license and version before merging). If a dependency is already covered by its own license file in the built app bundle, link it here as well.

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

## Architectural Inspiration (no code copied)

The following MIT-licensed projects informed Jyst's architecture; no source code is copied verbatim:

* [`pasrom/meeting-transcriber`](https://github.com/pasrom/meeting-transcriber) — MIT
* [`r3dbars/transcripted`](https://github.com/r3dbars/transcripted) — MIT
* [`rokib16x/listnr`](https://github.com/rokib16x/listnr) — MIT

---

## Downloaded Model Weights

Speech/diarization model weights downloaded at runtime may carry their own licenses separate from Jyst and from the inference libraries. Record each downloaded model and its license here before public release.
