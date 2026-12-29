#!/usr/bin/env bash
# Regenerates the scenario-harness fixture PCM files under
# `Tests/JystAudioTests/ScenarioFixtures/`. The fixtures are committed
# to the repo (SPEC §16.2); this script exists for reproducibility
# and when a new fixture is added.
#
# The pipeline is: `say` renders TTS to AIFF → `afconvert` down-samples
# to 16 kHz mono Int16 LE raw PCM. Lane A writes Int16 LE, Lane B
# writes Float32 LE (SPEC §6.1) — but the canned recorders read our
# own Int16 fixtures and convert to Float32 when pumping through
# `liveSink`, so one fixture format serves both lanes.
#
# These are smoke fixtures, not quality fixtures. ASR is skipped by
# the scenario harness; fixtures only drive signal presence /
# absence through the coordinator (SPEC §16.2). Real ASR quality
# lives in `JystAsrQualityTests` (SPEC §16.3).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="$REPO_ROOT/Tests/JystAudioTests/ScenarioFixtures"
mkdir -p "$OUT_DIR"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

render_pcm() {
    local name="$1"
    local voice="$2"
    local text="$3"
    local aiff="$TMP_DIR/$name.aiff"
    local wav="$TMP_DIR/$name.wav"
    local pcm="$OUT_DIR/$name.pcm"

    # 1. say renders AIFF at its native rate (default 22.05 kHz).
    # 2. afconvert resamples to 16 kHz mono Int16 LE WAV.
    # 3. Extract the `data` chunk payload — parsing the offset
    #    rather than assuming a fixed 44-byte header, because
    #    afconvert is free to insert JUNK / FLLR alignment chunks
    #    and a future toolchain bump would silently shift the
    #    payload by an odd number of bytes (Int16 samples
    #    byte-swapped, fixtures become noise).
    say -v "$voice" -o "$aiff" "$text"
    afconvert -f WAVE -d LEI16@16000 -c 1 "$aiff" "$wav"
    python3 - "$wav" "$pcm" <<'PY'
import struct, sys
with open(sys.argv[1], 'rb') as f:
    blob = f.read()
assert blob[:4] == b'RIFF' and blob[8:12] == b'WAVE', 'not a WAVE file'
idx = blob.index(b'data', 12)
size = struct.unpack('<I', blob[idx + 4:idx + 8])[0]
with open(sys.argv[2], 'wb') as f:
    f.write(blob[idx + 8:idx + 8 + size])
PY

    local bytes
    bytes="$(stat -f%z "$pcm")"
    echo "  $name: $bytes bytes ($(( bytes / 32000 )) s approx)"
}

echo "Rendering scenario fixtures to $OUT_DIR"
render_pcm "mic-voice" "Samantha" \
    "This is a short test recording of my voice to validate that lane A captures microphone input through the recording coordinator."
render_pcm "system-voice" "Daniel" \
    "This is system audio playback from a simulated meeting application, representing what lane B captures from a Zoom or Teams call."
# Pure-zero silence fixture — `say "[[slnc ...]]"` emits low-level
# breath/click artifacts that cross the §6.4 RMS threshold (0.0005
# ≈ Int16 16). We need actual silence so the "no sound arriving"
# amber warning is deterministic. 10 s @ 16 kHz mono Int16 = 320 KB.
dd if=/dev/zero of="$OUT_DIR/silence-10s.pcm" bs=32000 count=10 status=none
echo "  silence-10s: $(stat -f%z "$OUT_DIR/silence-10s.pcm") bytes (10 s pure zeros)"

echo "Done. Commit the fixtures with:"
echo "  git add $OUT_DIR"
