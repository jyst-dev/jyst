#!/usr/bin/env bash
# Regenerates the Lane B diarization smoke fixture at
# `Tests/JystCoreTests/Fixtures/multi_speaker.laneB.f32.raw` (used by
# `DiarizerFixtureSmokeTests`, opt-in behind `JYST_DIARIZATION_TESTS=1`).
#
# The fixture is a ~22 s synthetic two-speaker conversation at
# 16 kHz mono Float32 raw PCM — the format Lane B spools per SPEC §6.1
# (what `JystAudio.SystemAudioRecorder` writes). Used to smoke the
# full pipeline end-to-end (ASR → Sortformer → SpeakerLabeler).
#
# TTS voices alone collapsed to a single Sortformer speaker (acoustic
# variation too small). Fred (robotic male) + Karen (Australian
# female) with a ±100 cent pitch shift each give Sortformer enough
# separation to label the two voices distinctly in the smoke test.
#
# This is a SMOKE fixture, not a quality fixture — real diarization /
# WER quality lives in FluidAudio's `diarization-benchmark` CLI
# (17.7 % DER on AMI, published upstream).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="$REPO_ROOT/Tests/JystCoreTests/Fixtures"
mkdir -p "$OUT_DIR"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

cd "$TMP_DIR"

# Four conversational turns, alternating voices.
say -v Fred  -o fred1.aiff   "Hello, this is Alex. I think we should ship the diarization work this week."
say -v Karen -o karen1.aiff  "I agree, but let me finish the Settings panel first before we cut a release."
say -v Fred  -o fred2.aiff   "Sure, that makes sense. Let's sync on Thursday to go over the release checklist."
say -v Karen -o karen2.aiff  "Sounds good. I will also run the Homebrew cask through a dry install."

# Pitch-shift each voice slightly away from the other so Sortformer
# has enough acoustic separation to distinguish them.
sox fred1.aiff  fred1.hi.aiff  pitch 100
sox fred2.aiff  fred2.hi.aiff  pitch 100
sox karen1.aiff karen1.lo.aiff pitch -200
sox karen2.aiff karen2.lo.aiff pitch -200

# 0.5 s silence spacer between turns (mirror of a natural turn gap).
sox -n -r 22050 -c 1 silence.aiff trim 0 0.5

sox fred1.hi.aiff silence.aiff \
    karen1.lo.aiff silence.aiff \
    fred2.hi.aiff silence.aiff \
    karen2.lo.aiff \
    conversation.aiff

# Convert to the Lane B format: 16 kHz mono Float32 raw PCM.
sox conversation.aiff -r 16000 -c 1 -e float -b 32 \
    "$OUT_DIR/multi_speaker.laneB.f32.raw"

echo "Wrote $OUT_DIR/multi_speaker.laneB.f32.raw"
ls -la "$OUT_DIR/multi_speaker.laneB.f32.raw"
