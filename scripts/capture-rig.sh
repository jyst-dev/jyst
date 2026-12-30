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
# by nothing, and never touches the login keychain. Its password is next to it,
# so another program running as you could sign itself as the rig and share those
# permissions. To undo that, delete .local/capture-rig/ and remove CaptureRig in
# System Settings > Privacy & Security.

set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

IDENTITY_DIR="$PWD/.local/capture-rig"
KEYCHAIN="$IDENTITY_DIR/signing.keychain-db"
WORK_DIR="$PWD/.build/capture-rig"
RIG_APP="$WORK_DIR/CaptureRig.app"
FAKE_CALL_APP="$WORK_DIR/FakeCall.app"
RIG_BIN="$RIG_APP/Contents/MacOS/CaptureRig"
RECORDINGS="$WORK_DIR/recordings"
RIG_PID="$WORK_DIR/rig.pid"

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

# Signs from a temporary copy of the keychain. macOS can lock the original, or
# keep refusing its correct password, and would then ask the user for it.
#
# The hardened runtime keeps other programs from loading code into the rig and
# using its permissions.
sign_all() (
    copy=$(mktemp -d)
    trap 'security delete-keychain "$copy/signing.keychain-db" 2>/dev/null; rm -rf "$copy"' EXIT
    cp "$KEYCHAIN" "$copy/signing.keychain-db"
    security unlock-keychain -p "$(cat "$IDENTITY_DIR/password")" "$copy/signing.keychain-db"
    sign() {
        codesign --force --sign "$(cat "$IDENTITY_DIR/fingerprint")" \
            --keychain "$copy/signing.keychain-db" \
            --options runtime --entitlements "$WORK_DIR/entitlements.plist" \
            --identifier "$1" "$2"
    }
    sign dev.jyst.FakeCall.audio "$FAKE_CALL_APP/Contents/Helpers/FakeCallAudio"
    sign dev.jyst.CaptureRig "$RIG_APP"
)

[[ -f "$IDENTITY_DIR/password" ]] || create_identity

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
cat >"$WORK_DIR/entitlements.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.device.audio-input</key><true/>
</dict>
</plist>
PLIST
sign_all

# Only does something when the script ends before the rig, as after Ctrl-C.
stop_rig() {
    local pid
    [[ -f "$RIG_PID" ]] || return 0
    pid=$(cat "$RIG_PID")
    if [[ "$(ps -o comm= -p "$pid" 2>/dev/null)" == "$RIG_BIN" ]]; then
        kill -9 "$pid" 2>/dev/null || true
        while kill -0 "$pid" 2>/dev/null; do sleep 0.1; done
    fi
    rm -f "$RIG_PID"
}

# Also runs first, for a run that was killed before it could clean up.
clean_up() {
    stop_rig
    # Before restoring, which can fail: the recordings hold whatever the
    # microphone heard in the room.
    [[ "$KEEP_AUDIO" == 1 ]] || rm -rf "$RECORDINGS"
    "$RIG_BIN" restore "$WORK_DIR"
}
clean_up
trap clean_up EXIT

REPORT="$WORK_DIR/report.txt"
rm -f "$REPORT"
: >"$WORK_DIR/stderr.log"
# `open` makes macOS check the rig's own permissions, not the terminal's.
open -W -n -g --stderr "$WORK_DIR/stderr.log" "$RIG_APP" \
    --args run "$WORK_DIR" "$FAKE_CALL_APP" ${SCENARIOS[@]+"${SCENARIOS[@]}"}
cat "$WORK_DIR/stderr.log" >&2

if [[ ! -f "$REPORT" ]]; then
    echo "capture rig: stopped without writing a report" >&2
    exit 1
fi
cat "$REPORT"
[[ "$(tail -n 1 "$REPORT")" == PASSED ]]
