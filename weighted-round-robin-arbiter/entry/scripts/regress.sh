#!/usr/bin/env bash
# Build and run the full regression in two DUT configurations:
#   <TAG>     : N=32, PRIORITY_W=4 (MAS §15 defaults)  - every test
#   <TAG>_n4  : N=4,  PRIORITY_W=4 (smallest N in MAS §3) - tests in tests/n4.list
#
#   scripts/regress.sh [RTL_DIR] [TAG]
#
# Directed tests use seed 1; random tests run once per seed in SEEDS (default "1 2 3").
# Exit status is non-zero if any test fails.
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
RTL_DIR="${1:-${RTL_DIR:-$ENTRY/../sample/rtl}}"
TAG="${2:-${TAG:-baseline}}"
SEEDS="${SEEDS:-1 2 3}"
list() { sed -e 's/#.*//' -e '/^\s*$/d' "$ENTRY/tests/$1"; }

DEFINES=""                    bash "$ENTRY/scripts/build.sh" "$RTL_DIR" "$TAG"    || exit 2
DEFINES="+define+WRR_N=4"     bash "$ENTRY/scripts/build.sh" "$RTL_DIR" "${TAG}_n4" || exit 2

pass=0; fail=0; failed=()
runone() { if bash "$ENTRY/scripts/run.sh" "$1" "$2" "$3"; then pass=$((pass+1)); else fail=$((fail+1)); failed+=("$3:$1:$2"); fi; }
for t in $(list directed.list); do runone "$t" 1 "$TAG"; done
for t in $(list random.list);   do for s in $SEEDS; do runone "$t" "$s" "$TAG"; done; done
for t in $(list n4.list);       do for s in $SEEDS; do runone "$t" "$s" "${TAG}_n4"; done; done
echo "=================================================="
echo "REGRESSION [$TAG] RTL=$RTL_DIR : $pass passed, $fail failed"
for f in "${failed[@]}"; do echo "  failed: $f"; done
[[ $fail -eq 0 ]]
