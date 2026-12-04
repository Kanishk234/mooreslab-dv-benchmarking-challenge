#!/usr/bin/env bash
# Build and run the full regression.
#
#   scripts/regress.sh [RTL_DIR] [TAG]
#
# Directed tests run with seed 1; the random tests run with SEEDS (default "1 2 3 4 5").
# Exit status is non-zero if any test fails.
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
RTL_DIR="${1:-${RTL_DIR:-$ENTRY/../sample/rtl}}"
TAG="${2:-${TAG:-baseline}}"
SEEDS="${SEEDS:-1 2 3 4 5}"

bash "$ENTRY/scripts/build.sh" "$RTL_DIR" "$TAG" || exit 2

DIRECTED=$(sed -e 's/#.*//' -e '/^\s*$/d' "$ENTRY/tests/directed.list")
RANDOM_T=$(sed -e 's/#.*//' -e '/^\s*$/d' "$ENTRY/tests/random.list")

pass=0; fail=0; failed=()
for t in $DIRECTED; do
  if bash "$ENTRY/scripts/run.sh" "$t" 1 "$TAG"; then pass=$((pass+1)); else fail=$((fail+1)); failed+=("$t:1"); fi
done
for t in $RANDOM_T; do
  for s in $SEEDS; do
    if bash "$ENTRY/scripts/run.sh" "$t" "$s" "$TAG"; then pass=$((pass+1)); else fail=$((fail+1)); failed+=("$t:$s"); fi
  done
done
echo "=================================================="
echo "REGRESSION [$TAG] RTL=$RTL_DIR : $pass passed, $fail failed"
for f in "${failed[@]}"; do echo "  failed: $f"; done
[[ $fail -eq 0 ]]
