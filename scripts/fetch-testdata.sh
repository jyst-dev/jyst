#!/usr/bin/env bash
# Fetch a canonical ASR test corpus for SPEC §16 quality gating.
#
# Pulls LibriSpeech dev-clean (public, ~15 MB FLAC subset) and
# converts a handful of clips to 16 kHz mono WAV with matching
# reference transcripts, writing to .local/testdata/corpus/.
#
# This script is user-driven — nothing downloads automatically. The
# first run prompts for confirmation so a casual clone does not pull
# ~340 MB of audio before anyone has asked for the quality harness.
#
# You can also point the harness at your own corpus by setting
# JYST_TESTDATA_DIR to a directory containing `<stem>.wav` +
# `<stem>.ref.txt` pairs. See `scripts/fixture-say.sh` for the TTS
# smoke fixture that lets you try the harness without any download.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CORPUS_DIR="$REPO_ROOT/.local/testdata/corpus"

# LibriSpeech dev-clean is CC-BY-4.0. ~337 MB tarball; the ten clips
# we extract are a few megabytes.
LIBRI_URL="https://www.openslr.org/resources/12/dev-clean.tar.gz"
LIBRI_CHECKSUM="42e2234ba48799c1f50f24a7926300a1"  # md5 of the tarball
WANTED_CLIPS=10

echo "LibriSpeech dev-clean"
echo "  License: CC-BY-4.0 (OpenSLR)"
echo "  Tarball: ~337 MB from $LIBRI_URL"
echo "  Extracted samples for Jyst: $WANTED_CLIPS clips (~6 MB total)"
echo "  Destination: $CORPUS_DIR"
echo
read -r -p "Download and extract? [y/N] " answer
case "$answer" in
    [yY][eE][sS] | [yY]) ;;
    *)
        echo "Aborted by user."
        # User declining is not an error; exit 0 so callers that
        # distinguish "aborted intentionally" from "checksum failed"
        # (exit 2) or "sox missing" (exit 1 from earlier) can tell.
        exit 0
        ;;
esac

if ! command -v sox > /dev/null 2>&1; then
    echo "error: 'sox' is required to decode LibriSpeech FLAC clips." >&2
    echo "Install it with 'brew install sox' and re-run." >&2
    exit 1
fi

mkdir -p "$CORPUS_DIR"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "Downloading tarball…"
curl --fail --location --output "$TMP_DIR/dev-clean.tar.gz" "$LIBRI_URL"

echo "Verifying checksum…"
actual="$(md5 -q "$TMP_DIR/dev-clean.tar.gz")"
if [[ "$actual" != "$LIBRI_CHECKSUM" ]]; then
    echo "error: checksum mismatch." >&2
    echo "  expected: $LIBRI_CHECKSUM" >&2
    echo "  actual:   $actual" >&2
    exit 2
fi

echo "Extracting…"
tar -xzf "$TMP_DIR/dev-clean.tar.gz" -C "$TMP_DIR"

echo "Picking $WANTED_CLIPS clips…"
count=0
# LibriSpeech layout: <root>/LibriSpeech/dev-clean/<spk>/<chap>/
#   <spk-chap-utt>.flac  and  <spk>-<chap>.trans.txt (one line per
#   utterance in the chapter).
while IFS= read -r flac; do
    [[ $count -ge $WANTED_CLIPS ]] && break
    stem="$(basename "$flac" .flac)"
    chap_dir="$(dirname "$flac")"
    # stem = "<spk>-<chap>-<utt>". Strip the trailing "-<utt>" to get
    # the "<spk>-<chap>" prefix that names the chapter's trans.txt.
    trans_file="$chap_dir/${stem%-*}.trans.txt"
    ref_line="$(grep -E "^$stem " "$trans_file" || true)"
    [[ -z "$ref_line" ]] && continue
    reference="${ref_line#$stem }"

    sox "$flac" -r 16000 -c 1 -b 16 "$CORPUS_DIR/libri-$stem.wav"
    printf '%s\n' "$reference" > "$CORPUS_DIR/libri-$stem.ref.txt"
    echo "  wrote libri-$stem.wav"
    count=$((count + 1))
done < <(find "$TMP_DIR/LibriSpeech/dev-clean" -name '*.flac' | sort)

echo
echo "Imported $count LibriSpeech clips into $CORPUS_DIR."
echo "Run the quality harness:"
echo "  JYST_ASR_TESTS=1 swift test --filter JystAsrQualityTests"
echo
echo "Per-sample WER baselines are tracked in the repo at"
echo "  Tests/JystAsrQualityTests/baselines.json"
echo "Edit it after re-measuring on a new model/FluidAudio/hardware."
