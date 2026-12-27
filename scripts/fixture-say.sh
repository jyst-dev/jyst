#!/usr/bin/env bash
# Generates a deterministic TTS fixture for the ASR-quality harness
# (SPEC §16). Uses macOS's built-in `say` and `afconvert` so no
# external corpus is needed to prove the harness runs end-to-end.
#
# Output: .local/testdata/corpus/
#   tts-fox.wav      — 16 kHz mono WAV
#   tts-fox.ref.txt  — the reference sentence
#
# This is a smoke sample, not a WER baseline. TTS speech has acoustic
# artifacts (overly clean prosody, no breathing) that let Parakeet
# score better than it does on human speech, so the WER printed by
# the harness here is not a quality signal — the point is to verify
# the pipeline runs. Real baselines come from a human-speech corpus
# fetched via `scripts/fetch-testdata.sh`.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CORPUS_DIR="$REPO_ROOT/.local/testdata/corpus"
NAME="tts-fox"

REFERENCE="The quick brown fox jumps over the lazy dog, but the dog remains asleep. On a quiet morning, five boxing wizards jump quickly, while twenty blue umbrellas unfurl in the gentle breeze."

mkdir -p "$CORPUS_DIR"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# Step 1: synthesize via say to AIFF (it's `say`'s native container).
say --voice=Samantha --rate=180 \
    --output-file="$TMP_DIR/raw.aiff" \
    "$REFERENCE"

# Step 2: resample + down-mix to 16 kHz mono, linear PCM 16-bit WAV.
# WAV = WAVE container. LEI16 = 16-bit little-endian integer samples.
afconvert \
    -f WAVE \
    -d LEI16@16000 \
    -c 1 \
    "$TMP_DIR/raw.aiff" \
    "$CORPUS_DIR/$NAME.wav"

# Step 3: write the reference transcript.
printf '%s\n' "$REFERENCE" > "$CORPUS_DIR/$NAME.ref.txt"

echo "wrote $CORPUS_DIR/$NAME.wav"
echo "wrote $CORPUS_DIR/$NAME.ref.txt"
echo
echo "Run the quality harness against this fixture:"
echo "  JYST_ASR_TESTS=1 swift test --filter JystAsrQualityTests"
