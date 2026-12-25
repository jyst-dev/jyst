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
python3 - <<'PY'
import json, subprocess, sys

try:
    raw = subprocess.check_output(
        ["swift", "package", "dump-package"], stderr=subprocess.PIPE
    )
except subprocess.CalledProcessError as exc:
    sys.stderr.write("precheck: swift package dump-package failed:\n")
    sys.stderr.write(exc.stderr.decode("utf-8", "replace"))
    sys.exit(1)

pkg = json.loads(raw)
errors = []

tools_version = (pkg.get("toolsVersion") or {}).get("_version")
if tools_version != "6.2.0":
    errors.append(f"toolsVersion must be 6.2.0 (got {tools_version!r})")

platforms = pkg.get("platforms") or []
expected_platforms = [{"platformName": "macos", "version": "14.2", "options": []}]
if platforms != expected_platforms:
    errors.append(
        f"platforms must be exactly [.macOS(\"14.2\")] (got {platforms!r})"
    )

langs = pkg.get("swiftLanguageVersions") or []
if langs != ["6"]:
    errors.append(f"swiftLanguageModes must be exactly [.v6] (got {langs!r})")

for target in pkg.get("targets") or []:
    name = target.get("name", "<unnamed>")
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

if errors:
    print("precheck: Package.swift drifted from SPEC §2 toolchain pins:", file=sys.stderr)
    for err in errors:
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
finding_count=$(python3 -c "
import json, sys
with open('$CODEQL_SARIF') as f:
    d = json.load(f)
print(sum(len(r.get('results', [])) for r in d.get('runs', [])))
")

if [[ "$finding_count" -gt 0 ]]; then
    echo >&2
    bold "precheck: CodeQL reported $finding_count finding(s). See $CODEQL_SARIF."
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
# `|| true` keeps `set -e` from killing the script silently if Periphery
# itself ever starts exiting non-zero (we would lose the output and the
# user would see nothing).
periphery_out=$(mktemp -t jyst-periphery.XXXXXX)
trap 'rm -f "$periphery_out"' EXIT
periphery scan --format json >"$periphery_out" 2>&1 || true
cat "$periphery_out"
finding_count=$(python3 - "$periphery_out" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    raw = f.read()
start = raw.find("[")
if start < 0:
    print("ERR_NO_JSON")
    sys.exit(0)
try:
    print(len(json.loads(raw[start:])))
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
