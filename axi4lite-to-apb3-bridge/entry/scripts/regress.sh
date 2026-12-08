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
# Machine-readable per-test status: one JSON object per run in build/$TAG/status.jsonl
# (test, seed, tag, result, first failing line, log path, functional-coverage line of the run).
STATUS="${BUILD_ROOT:-$ENTRY/build}/$TAG/status.jsonl"
: > "$STATUS"
jesc() { sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr -d '\r\n'; }
runone() {
  local out res log first fc
  out=$(bash "$ENTRY/scripts/run.sh" "$1" "$2" "$3"); res=$?
  echo "$out"
  log="${BUILD_ROOT:-$ENTRY/build}/$3/logs/${1}_s${2}.log"
  first=$(echo "$out" | sed -n 's/^ *first: //p' | jesc)
  fc=$(grep -m1 -E '^FCOV-GOAL .* ALL ' "$log" 2>/dev/null | jesc)
  printf '{"test":"%s","seed":%s,"tag":"%s","result":"%s","first_error":"%s","fcov":"%s","log":"logs/%s_s%s.log"}\n' \
    "$1" "$2" "$3" "$([[ $res -eq 0 ]] && echo PASS || echo FAIL)" "$first" "$fc" "$1" "$2" >> "$STATUS"
  if [[ $res -eq 0 ]]; then pass=$((pass+1)); else fail=$((fail+1)); failed+=("$1:$2"); fi
}
for t in $(list "$DIRECTED"); do runone "$t" 1 "$TAG"; done
for t in $(list "$RANDOM_LIST");   do for s in $SEEDS; do runone "$t" "$s" "$TAG"; done; done
echo "=================================================="
echo "REGRESSION [$TAG] RTL=$RTL_DIR : $pass passed, $fail failed (per-test status: $STATUS)"
for f in "${failed[@]}"; do echo "  failed: $f"; done
[[ $fail -eq 0 ]]
