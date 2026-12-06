#!/usr/bin/env bash
# Build and run the full regression.
#
#   scripts/regress.sh [RTL_DIR] [TAG]
#
# Directed tests run with DIRECTED_SEEDS (default "1 2 3"): their scenario is fixed, but
# payload fields (data values, idle gaps, reset widths) come from $urandom, so three seeds
# vary the incidental values while keeping every directed check. The random tests run
# with SEEDS (default "1 2 3 4 5"). Then TS-10 (4-state X sign-off on Icarus) runs when
# iverilog is on PATH. Exit status is non-zero if any test fails.
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
RTL_DIR="${1:-${RTL_DIR:-$ENTRY/../sample/rtl}}"
TAG="${2:-${TAG:-baseline}}"
SEEDS="${SEEDS:-1 2 3 4 5}"
DIRECTED_SEEDS="${DIRECTED_SEEDS:-1 2 3}"

bash "$ENTRY/scripts/build.sh" "$RTL_DIR" "$TAG" || exit 2

DIRECTED=$(sed -e 's/#.*//' -e '/^\s*$/d' "$ENTRY/tests/directed.list")
RANDOM_T=$(sed -e 's/#.*//' -e '/^\s*$/d' "$ENTRY/tests/random.list")

pass=0; fail=0; failed=()
for t in $DIRECTED; do
  for s in $DIRECTED_SEEDS; do
    if bash "$ENTRY/scripts/run.sh" "$t" "$s" "$TAG"; then pass=$((pass+1)); else fail=$((fail+1)); failed+=("$t:$s"); fi
  done
done
for t in $RANDOM_T; do
  for s in $SEEDS; do
    if bash "$ENTRY/scripts/run.sh" "$t" "$s" "$TAG"; then pass=$((pass+1)); else fail=$((fail+1)); failed+=("$t:$s"); fi
  done
done
if command -v iverilog > /dev/null; then
  if bash "$ENTRY/scripts/run_x4.sh" "$RTL_DIR" > /dev/null; then pass=$((pass+1)); else fail=$((fail+1)); failed+=("TS-10:x4state"); fi
else
  echo "TS-10 skipped: iverilog not on PATH"
fi
echo "=================================================="
echo "REGRESSION [$TAG] RTL=$RTL_DIR : $pass passed, $fail failed"
for f in "${failed[@]}"; do echo "  failed: $f"; done
[[ $fail -eq 0 ]]
