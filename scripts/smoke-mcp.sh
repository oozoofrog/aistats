#!/bin/bash
# Compile the self-contained driver outside the app and use its private, temporary data directory.
set -euo pipefail
CLI=${1:?usage: smoke-mcp.sh /path/to/cydeck}
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT=${TMPDIR:-/tmp}
if [[ -d /Volumes/InternalFast/build/cydeck ]]; then ROOT=/Volumes/InternalFast/build/cydeck; fi
OUT=$(mktemp -d "$ROOT/cydeck-smoke.XXXXXX")
trap 'rm -rf "$OUT"' EXIT
BUILD=(swiftc "$HERE"/Checks/Sources/Checks/*.swift -o "$OUT/Checks")
if command -v eyebuild >/dev/null; then
  eyebuild lock cydeck-smoke -- "${BUILD[@]}"
else
  "${BUILD[@]}"
fi
"$OUT/Checks" "$CLI"
