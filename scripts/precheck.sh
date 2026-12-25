#!/usr/bin/env bash
# scripts/precheck.sh — local pre-PR gate for Jyst.
#
# Runs, in order:
#   1. swift build
#   2. swift test
#   3. swift format lint --strict
#   4. CodeQL (swift database create + analyze with codeql/swift-queries)
#
# Exits non-zero on the first failure. Intended to be run before `gh pr create`
# and again on each revision that touches Swift code. GitHub Actions is NOT
# used as a merge gate on this repo — see CLAUDE.md "Local pre-PR checks"
# for why (macOS arm64 runner capacity failures).
#
# First-time setup (once per machine):
#   brew install --cask codeql
#   codeql pack download codeql/swift-queries

set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

# Collect only the Swift sources we actually ship — matches the CI lint target.
SWIFT_TARGETS=(Sources Tests Package.swift)
CODEQL_DB=".codeql-db"
CODEQL_SARIF=".codeql.sarif"

bold() { printf '\033[1m%s\033[0m\n' "$*"; }

bold "==> swift build"
swift build

bold "==> swift test"
swift test

bold "==> swift format lint --strict"
if ! command -v swift >/dev/null 2>&1 || ! swift format --version >/dev/null 2>&1; then
    echo "precheck: swift format unavailable" >&2
    exit 1
fi
swift format lint --strict --recursive "${SWIFT_TARGETS[@]}"

bold "==> codeql database create (swift)"
if ! command -v codeql >/dev/null 2>&1; then
    cat >&2 <<'EOF'
precheck: codeql CLI not found. Install once with:
    brew install --cask codeql
    codeql pack download codeql/swift-queries
EOF
    exit 1
fi
# Clean build so CodeQL's extractor observes every Swift source, not just the
# ones a prior incremental build happened to recompile.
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

echo
bold "precheck: all green (build, test, lint, codeql)"
