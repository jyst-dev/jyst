#!/usr/bin/env bash
# scripts/precheck.sh — local pre-PR gate for Jyst.
#
# Runs, in order:
#   1. Toolchain pin check (SPEC §2): tools-version, platforms,
#      swiftLanguageModes, warnings-as-errors — Swift 6 mode is what
#      makes strict concurrency complete, so a pin drift silently
#      weakens that guarantee.
#   2. swift build
#   3. swift test
#   4. swift format lint --strict
#   5. CodeQL (swift database create + analyze with codeql/swift-queries)
#   6. Periphery (dead-code detection)
#
# Exits non-zero on the first failure. Intended to be run before `gh pr create`
# and again on each revision that touches Swift code. GitHub Actions is NOT
# used as a merge gate on this repo — see CLAUDE.md "Local pre-PR checks"
# for why (macOS arm64 runner capacity failures).
#
# First-time setup (once per machine):
#   brew install --cask codeql
#   codeql pack download codeql/swift-queries
#   brew install periphery

set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

# Apple Silicon only — SPEC §2 pins the build target and the INDEX_STORE_PATH
# below bakes the arm64-apple-macosx triple into the path convention.
# Use sysctl to see the actual hardware, so a Rosetta-opened Terminal
# (uname -m == x86_64) on an M-series Mac is not rejected as "wrong arch".
if [[ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" != "1" ]]; then
    echo "precheck: Jyst targets Apple Silicon (SPEC §2); this machine reports no arm64 hardware" >&2
    exit 1
fi

# Report missing tools before running expensive steps. codeql + periphery
# are both optional per the "only a `.swift` touch triggers the gate"
# convention in CLAUDE.md, but the gate itself requires them.
for tool in swift codeql periphery; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        case "$tool" in
            codeql)   hint='brew install --cask codeql && codeql pack download codeql/swift-queries' ;;
            periphery) hint='brew install periphery   # deprecated upstream — see CLAUDE.md' ;;
            swift)    hint='install Xcode from the App Store' ;;
        esac
        echo "precheck: $tool not found on PATH. Install once with:" >&2
        echo "    $hint" >&2
        exit 1
    fi
done
if ! swift format --version >/dev/null 2>&1; then
    echo "precheck: 'swift format' subcommand unavailable in this toolchain" >&2
    exit 1
fi

# Collect only the Swift sources we actually ship — matches the CI lint target.
SWIFT_TARGETS=(Sources Tests Package.swift)
CODEQL_DB=".codeql-db"
CODEQL_SARIF=".codeql.sarif"
INDEX_STORE_BUILD_CMD="swift build --build-system native --enable-index-store"
INDEX_STORE_PATH=".build/arm64-apple-macosx/debug/index/store"

bold() { printf '\033[1m%s\033[0m\n' "$*"; }

bold "==> toolchain pin check (SPEC §2)"
# Guards against silent Package.swift downgrades. Swift 6 language mode is
# what makes strict concurrency complete; dropping the mode, loosening the
# platform floor, adding extra platforms, or stripping warnings-as-errors
# would weaken the build without breaking it. `swift package dump-package`
# exposes the parsed manifest as JSON — authoritative, immune to the fact
# that Package.swift's header comment echoes these settings verbatim.
#
# Checks both the root package and each path-local subpackage under
# Packages/. A re-vendor that silently relaxes the pins in the subpackage
# would otherwise sneak past; the per-file "Adapted from …" header is the
# only other signal, and it rots.
#
# Also checks JystApp.xcodeproj/project.pbxproj directly: the Xcode target
# does not go through SwiftPM, so dump-package never sees SWIFT_VERSION,
# SWIFT_STRICT_CONCURRENCY, SWIFT_TREAT_WARNINGS_AS_ERRORS,
# MACOSX_DEPLOYMENT_TARGET, or the ARCHS=arm64 pin. We parse the pbxproj
# instead of invoking `xcodebuild -showBuildSettings` because xcodebuild
# adds ~2s per call and the fields we care about are set-or-not in the
# project-level configs — a grep on the two blocks is enough.
python3 - <<'PY'
import json, re, subprocess, sys
from pathlib import Path

# Subpackage carve-outs: targets declared in a non-Swift language legitimately
# have no Swift settings and are skipped by the warnings-as-error check.
PACKAGES = [
    ("root", ".", set()),
    (
        "AudioTapLib",
        "Packages/AudioTap",
        {"CExceptionCatcher", "CMicInput"},
    ),
]

def check(label, path, non_swift_targets):
    try:
        raw = subprocess.check_output(
            ["swift", "package", "--package-path", path, "dump-package"],
            stderr=subprocess.PIPE,
        )
    except subprocess.CalledProcessError as exc:
        sys.stderr.write(
            f"precheck: swift package dump-package failed for {label}:\n"
        )
        sys.stderr.write(exc.stderr.decode("utf-8", "replace"))
        sys.exit(1)

    pkg = json.loads(raw)
    errors = []

    tools_version = (pkg.get("toolsVersion") or {}).get("_version")
    if tools_version != "6.2.0":
        errors.append(f"toolsVersion must be 6.2.0 (got {tools_version!r})")

    platforms = pkg.get("platforms") or []
    expected_platforms = [
        {"platformName": "macos", "version": "14.2", "options": []}
    ]
    if platforms != expected_platforms:
        errors.append(
            f"platforms must be exactly [.macOS(\"14.2\")] (got {platforms!r})"
        )

    langs = pkg.get("swiftLanguageVersions") or []
    if langs != ["6"]:
        errors.append(f"swiftLanguageModes must be exactly [.v6] (got {langs!r})")

    for target in pkg.get("targets") or []:
        name = target.get("name", "<unnamed>")
        if name in non_swift_targets:
            continue
        settings = target.get("settings") or []
        has_warnings_as_error = any(
            (s.get("kind") or {}).get("treatAllWarnings", {}).get("_0") == "error"
            and s.get("tool") == "swift"
            for s in settings
        )
        if not has_warnings_as_error:
            errors.append(
                f"target {name!r} must apply .treatAllWarnings(as: .error) in swiftSettings"
            )

    return errors

all_errors = []
for label, path, exempt in PACKAGES:
    if not Path(path, "Package.swift").exists():
        continue
    for err in check(label, path, exempt):
        all_errors.append(f"[{label}] {err}")

XCODE_PBXPROJ = Path("JystApp.xcodeproj/project.pbxproj")
XCODE_CONFIGS = [
    ("Debug", "100000000000000000000003"),
    ("Release", "100000000000000000000004"),
]
XCODE_REQUIRED = {
    "SWIFT_VERSION": "6.0",
    "SWIFT_STRICT_CONCURRENCY": "complete",
    "SWIFT_TREAT_WARNINGS_AS_ERRORS": "YES",
    "MACOSX_DEPLOYMENT_TARGET": "14.2",
    "ARCHS": "arm64",
}

if XCODE_PBXPROJ.exists():
    text = XCODE_PBXPROJ.read_text()
    for name, cfg_id in XCODE_CONFIGS:
        block_match = re.search(
            rf"{cfg_id} /\* {name} \*/ = \{{(.*?)\n\t\t\}};",
            text,
            re.DOTALL,
        )
        if block_match is None:
            all_errors.append(
                f"[JystApp.xcodeproj] {name} build configuration {cfg_id} not found"
            )
            continue
        block = block_match.group(1)
        for key, want in XCODE_REQUIRED.items():
            hit = re.search(rf"\b{key} = ([^;]+);", block)
            if hit is None:
                all_errors.append(
                    f"[JystApp.xcodeproj/{name}] missing {key} = {want}"
                )
                continue
            got = hit.group(1).strip().strip('"')
            if got != want:
                all_errors.append(
                    f"[JystApp.xcodeproj/{name}] {key} must be {want!r} "
                    f"(got {got!r})"
                )

if all_errors:
    print(
        "precheck: Package.swift drifted from SPEC §2 toolchain pins:",
        file=sys.stderr,
    )
    for err in all_errors:
        print(f"  - {err}", file=sys.stderr)
    sys.exit(1)
PY

bold "==> swift build"
swift build

bold "==> swift test"
swift test

bold "==> swift format lint --strict"
swift format lint --strict --recursive "${SWIFT_TARGETS[@]}"

bold "==> codeql database create (swift)"
# Clean build so CodeQL's extractor observes every Swift source, not just
# the ones a prior incremental build happened to recompile.
swift package clean
codeql database create "$CODEQL_DB" \
    --language=swift \
    --source-root=. \
    --command="swift build" \
    --overwrite

bold "==> codeql database analyze (codeql/swift-queries)"
codeql database analyze "$CODEQL_DB" codeql/swift-queries \
    --format=sarif-latest \
    --output="$CODEQL_SARIF" \
    --sarif-category=swift

# Fail fast on any CodeQL finding. SARIF structure: runs[].results[].
# Vendored code under Packages/ is not re-litigated — any finding whose
# PRIMARY artifact URI starts with Packages/ is skipped. Primary-only
# so that a result whose sink is in Sources/ and whose related step
# happens to pass through Packages/ is still counted.
finding_count=$(python3 - "$CODEQL_SARIF" <<'PY'
import json, sys

def is_vendored(result):
    locations = result.get("locations") or []
    if not locations:
        return False
    primary = locations[0]
    uri = (
        (primary.get("physicalLocation") or {})
        .get("artifactLocation", {})
        .get("uri", "")
    )
    return uri.startswith("Packages/")

with open(sys.argv[1]) as f:
    doc = json.load(f)

total = 0
for run in doc.get("runs", []):
    for result in run.get("results", []):
        if not is_vendored(result):
            total += 1
print(total)
PY
)

if [[ "$finding_count" -gt 0 ]]; then
    echo >&2
    bold "precheck: CodeQL reported $finding_count non-vendored finding(s). See $CODEQL_SARIF."
    exit 1
fi

bold "==> swift build (index store, for Periphery)"
# Dedicated native-build-system pass so Periphery has an index store to
# read. Kept separate from CodeQL's build to avoid coupling our gate to
# CodeQL's swift-extractor wrapping behavior for -index-store-path.
$INDEX_STORE_BUILD_CMD
if [[ ! -d "$INDEX_STORE_PATH" ]]; then
    echo "precheck: expected index store at $INDEX_STORE_PATH after '$INDEX_STORE_BUILD_CMD' — swiftc did not emit it" >&2
    exit 1
fi

bold "==> periphery scan (dead-code detection)"
# Periphery 3.8.0 bug: `periphery scan` exits 0 whether findings exist or
# not, even with `strict: true` in .periphery.yml or `--strict` on the CLI.
# Gate on the JSON output being an empty array — stable across locales
# and does not depend on prose that may change between versions.
#
# stdout and stderr are captured to separate files so the JSON parser
# never sees stderr noise ("warning: When using the '--index-store-path'",
# future deprecation warnings) that could contain a stray '[' and derail
# raw.find("["). `|| true` keeps `set -e` from killing the script silently
# if Periphery itself ever starts exiting non-zero (we would lose the
# output and the user would see nothing).
periphery_out=$(mktemp -t jyst-periphery-out.XXXXXX)
periphery_err=$(mktemp -t jyst-periphery-err.XXXXXX)
trap 'rm -f "$periphery_out" "$periphery_err"' EXIT
periphery scan --format json >"$periphery_out" 2>"$periphery_err" || true
cat "$periphery_err" >&2
finding_count=$(python3 - "$periphery_out" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    raw = f.read().strip()
if not raw:
    print("ERR_NO_JSON")
    sys.exit(0)
try:
    print(len(json.loads(raw)))
except Exception as exc:
    print(f"ERR_PARSE:{exc}")
PY
)
if [[ "$finding_count" == ERR_* ]]; then
    echo >&2
    echo "precheck: Periphery output could not be parsed ($finding_count). Install periphery 3.8.x." >&2
    exit 1
fi
if [[ "$finding_count" -gt 0 ]]; then
    echo >&2
    echo "precheck: Periphery reported $finding_count dead-code finding(s)." >&2
    exit 1
fi

echo
bold "precheck: all green (toolchain pins, build, test, lint, codeql, periphery)"
