#!/usr/bin/env bash
# tongcut_core line-coverage gate (slice 15, blueprint 9.8).
#
# Runs the package's own test runner under the Dart VM service,
# collects coverage with package:coverage (pinned), formats lcov
# for lib/ only, and fails if total line coverage is below
# tools/coverage/core_coverage_floor.txt. The floor is a real
# measured regression floor (docs/PACKAGING_CI_DEPTH.md records
# the measurement), not the blueprint's aspirational 90% -- that
# number is claimed only if a measurement reaches it.
#
# Usage: tools/coverage/core_coverage.sh [out-dir]
# Requires: dart on PATH, network for `pub global activate`
# (CI) or a warm pub cache (local).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PKG="$REPO_ROOT/packages/tongcut_core"
OUT="${1:-$REPO_ROOT/build/coverage}"
PORT="${TC_COVERAGE_PORT:-18181}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"

command -v dart >/dev/null || { echo "ERROR: dart not found" >&2; exit 1; }
cd "$PKG"
dart pub get
# Pinned: coverage output format is part of the gate.
dart pub global activate coverage 1.16.2
export PATH="$HOME/.pub-cache/bin:$PATH"

LOG="$OUT/core-test.log"
rm -f "$LOG" "$OUT/coverage.json" "$OUT/lcov.info"
dart --enable-vm-service="$PORT" --pause-isolates-on-exit \
  test/run_tests.dart > "$LOG" 2>&1 &
TEST_PID=$!

# Wait for the VM service URI (includes its auth code).
URI=""
for _ in $(seq 1 60); do
  URI="$(grep -oE 'http://127\.0\.0\.1:[0-9]+/[A-Za-z0-9_=-]+/' "$LOG" \
         | head -1 || true)"
  [[ -n "$URI" ]] && break
  kill -0 "$TEST_PID" 2>/dev/null || break
  sleep 1
done
if [[ -z "$URI" ]]; then
  echo "ERROR: VM service URI never appeared; test log:" >&2
  tail -20 "$LOG" >&2 || true
  kill "$TEST_PID" 2>/dev/null || true
  exit 1
fi

collect_coverage --uri="$URI" --out="$OUT/coverage.json" \
  --wait-paused --resume-isolates
set +e
wait "$TEST_PID"
TEST_CODE=$?
set -e
cat "$LOG"
if [[ "$TEST_CODE" -ne 0 ]]; then
  echo "ERROR: tongcut_core tests failed (exit $TEST_CODE)" >&2
  exit 1
fi

format_coverage --lcov --in="$OUT/coverage.json" \
  --out="$OUT/lcov.info" --package="$PKG" --report-on=lib
python3 "$SCRIPT_DIR/check_lcov_floor.py" "$OUT/lcov.info"
