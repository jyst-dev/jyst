#!/usr/bin/env bash
# scripts/capture-rig.sh — record real audio through both lanes (SPEC §16).
#
#   ./scripts/capture-rig.sh                        run every scenario (~1 min)
#   ./scripts/capture-rig.sh microphone-change      run only the named ones
#   ./scripts/capture-rig.sh --keep-audio           keep the recordings
#
# Plays sweeps through the speakers and records the room, so it needs a quiet
# Mac that is not in a call. Two scenarios change the default microphone or
# output and put it back afterwards. Exits 1 if any check fails.
#
# The rig is signed with a certificate made here on first use, so macOS keeps
# its Microphone and System Audio Recording permissions between builds. The
# certificate lives in its own keychain under .local/capture-rig/, is trusted
# by nothing, and never touches the login keychain.

set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

IDENTITY_DIR="$PWD/.local/capture-rig"
KEYCHAIN="$IDENTITY_DIR/signing.keychain-db"
WORK_DIR="$PWD/.build/capture-rig"
RIG_APP="$WORK_DIR/CaptureRig.app"
FAKE_CALL_APP="$WORK_DIR/FakeCall.app"
RIG_BIN="$RIG_APP/Contents/MacOS/CaptureRig"
RECORDINGS="$WORK_DIR/recordings"

KEEP_AUDIO=0
SCENARIOS=()
for argument in "$@"; do
    case "$argument" in
        --keep-audio) KEEP_AUDIO=1 ;;
        -*) echo "capture rig: unknown option $argument" >&2 && exit 2 ;;
        *) SCENARIOS+=("$argument") ;;
    esac
done

create_identity() {
    local tmp password
    mkdir -p "$IDENTITY_DIR"
    chmod 700 "$IDENTITY_DIR"
    tmp=$(mktemp -d)
    password=$(/usr/bin/openssl rand -hex 16)
    cat >"$tmp/cert.cnf" <<'CNF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = Jyst Capture Rig (local)
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
        -config "$tmp/cert.cnf" -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
    /usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
        -out "$tmp/identity.p12" -passout "pass:$password"
    rm -f "$KEYCHAIN"
    security create-keychain -p "$password" "$KEYCHAIN"
    security unlock-keychain -p "$password" "$KEYCHAIN"
    security import "$tmp/identity.p12" -k "$KEYCHAIN" -P "$password" \
        -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple: -s -k "$password" \
        "$KEYCHAIN" >/dev/null 2>&1
    /usr/bin/openssl x509 -in "$tmp/cert.pem" -noout -fingerprint -sha1 |
        sed 's/.*=//; s/://g' >"$IDENTITY_DIR/fingerprint"
    # Written last: its presence means the identity is complete.
    (umask 077 && printf '%s' "$password" >"$IDENTITY_DIR/password")
    rm -rf "$tmp"
}

sign() {
    codesign --force --sign "$(cat "$IDENTITY_DIR/fingerprint")" --keychain "$KEYCHAIN" \
        --identifier "$1" "$2" 2>/dev/null
}

[[ -f "$IDENTITY_DIR/password" ]] || create_identity
security unlock-keychain -p "$(cat "$IDENTITY_DIR/password")" "$KEYCHAIN"

swift build --product jyst-capture-rig
BIN="$(swift build --product jyst-capture-rig --show-bin-path)/jyst-capture-rig"

mkdir -p "$RIG_APP/Contents/MacOS" "$FAKE_CALL_APP/Contents/Helpers"
cp "$BIN" "$RIG_BIN"
cp "$BIN" "$FAKE_CALL_APP/Contents/Helpers/FakeCallAudio"
cat >"$RIG_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>dev.jyst.CaptureRig</string>
    <key>CFBundleName</key><string>CaptureRig</string>
    <key>CFBundleExecutable</key><string>CaptureRig</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Jyst's capture test records test sounds with the microphone.</string>
    <key>NSAudioCaptureUsageDescription</key>
    <string>Jyst's capture test records test sounds from a stand-in call app.</string>
</dict>
</plist>
PLIST
sign dev.jyst.FakeCall.audio "$FAKE_CALL_APP/Contents/Helpers/FakeCallAudio"
sign dev.jyst.CaptureRig "$RIG_APP"

# Also runs first, for a run that was killed before it could clean up.
clean_up() {
    "$RIG_BIN" restore "$WORK_DIR"
    # The recordings hold whatever the microphone heard in the room.
    [[ "$KEEP_AUDIO" == 1 ]] || rm -rf "$RECORDINGS"
}
clean_up
trap clean_up EXIT

rm -f "$WORK_DIR/report.json"
: >"$WORK_DIR/stderr.log"
# `open` makes macOS check the rig's own permissions, not the terminal's.
open -W -n -g --stderr "$WORK_DIR/stderr.log" "$RIG_APP" \
    --args run "$WORK_DIR" "$FAKE_CALL_APP" ${SCENARIOS[@]+"${SCENARIOS[@]}"}
cat "$WORK_DIR/stderr.log" >&2

python3 - "$WORK_DIR/report.json" <<'PY'
import json, sys
try:
    with open(sys.argv[1]) as f:
        report = json.load(f)
except FileNotFoundError:
    sys.exit("capture rig: stopped without writing a report")
failed = False
for result in report["results"]:
    skipped = result.get("skipped")
    print(f"\n{result['scenario']}: {result['summary']}")
    if skipped:
        print(f"  SKIP  {skipped}")
    for check in result["checks"]:
        failed |= not check["passed"]
        print(f"  {'ok  ' if check['passed'] else 'FAIL'}  {check['name']}: {check['detail']}")
if report.get("error"):
    sys.exit(f"\ncapture rig: {report['error']}")
sys.exit(1 if failed else 0)
PY
