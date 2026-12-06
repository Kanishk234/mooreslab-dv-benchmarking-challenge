#!/usr/bin/env bash
# Build once and run the regression.
#
#   scripts/regress.sh [RTL_DIR] [TAG]
#
# Every test in tests/$DIRECTED (default directed.list) runs with seed 1; every test in
# tests/$RANDOM_LIST (default random.list) also runs once per seed in SEEDS (default
# "2 3 4 5"). Exit status is non-zero if any test fails. Build options pass through
# DEFINES (see build.sh), e.g. the 64-bit regression:
#   DEFINES="+define+BR_DW=64" DIRECTED=dw64.list RANDOM_LIST=dw64_random.list #     bash scripts/regress.sh dut_bugs/fixed_rtl dw64
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
RTL_DIR="${1:-${RTL_DIR:-$ENTRY/../sample/rtl}}"
TAG="${2:-${TAG:-baseline}}"
SEEDS="${SEEDS:-2 3 4 5}"
DIRECTED="${DIRECTED:-directed.list}"
RANDOM_LIST="${RANDOM_LIST:-random.list}"
list() { sed -e 's/#.*//' -e '/^\s*$/d' "$ENTRY/tests/$1"; }

bash "$ENTRY/scripts/build.sh" "$RTL_DIR" "$TAG" || exit 2

pass=0; fail=0; failed=()
runone() { if bash "$ENTRY/scripts/run.sh" "$1" "$2" "$3"; then pass=$((pass+1)); else fail=$((fail+1)); failed+=("$1:$2"); fi; }
for t in $(list "$DIRECTED"); do runone "$t" 1 "$TAG"; done
for t in $(list "$RANDOM_LIST");   do for s in $SEEDS; do runone "$t" "$s" "$TAG"; done; done
echo "=================================================="
echo "REGRESSION [$TAG] RTL=$RTL_DIR : $pass passed, $fail failed"
for f in "${failed[@]}"; do echo "  failed: $f"; done
[[ $fail -eq 0 ]]
