#!/usr/bin/env bash
# Build and run the regression in every DUT configuration (MAS §3/§15: N power of two, 4..64;
# PRIORITY_W = 4, CREDIT_W = 8):
#   <TAG>      N=32 (MAS default)     directed (seed 1) + random x SEEDS
#   <TAG>_n4   N=4  (smallest)        directed (seed 1) + random x SEEDS   (full list)
#   <TAG>_n8   N=8                    directed (seed 1) + random (seed 1)
#   <TAG>_n16  N=16                   directed (seed 1) + random (seed 1)
#   <TAG>_n64  N=64 (largest)         directed (seed 1) + random (seed 1)
#   <TAG>_n8_pw2 / <TAG>_n8_pw5   N=8 with PRIORITY_W = 2 / 5 (CREDIT_W = 8)
#                                 directed (seed 1) + random (seed 1): weight width corners
#   then TS-10 (4-state X sign-off, scripts/run_x4.sh) when iverilog is on PATH
#
#   scripts/regress.sh [RTL_DIR] [TAG]
#
# Environment: SEEDS (default "1 2 3"), CONFIGS (default "32 4 8 16 64"),
# PW_CONFIGS (default "2 5", N=8) to run a subset; PW_CONFIGS="" skips them.
# Exit status is non-zero if any build or test fails.
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
RTL_DIR="${1:-${RTL_DIR:-$ENTRY/../sample/rtl}}"
TAG="${2:-${TAG:-baseline}}"
SEEDS="${SEEDS:-1 2 3}"
CONFIGS="${CONFIGS:-32 4 8 16 64}"
PW_CONFIGS="${PW_CONFIGS-2 5}"
list() { sed -e 's/#.*//' -e '/^\s*$/d' "$ENTRY/tests/$1"; }
tag_of() { if [[ "$1" == 32 ]]; then echo "$TAG"; else echo "${TAG}_n$1"; fi; }

for n in $CONFIGS; do
  DEFINES="+define+WRR_N=$n" bash "$ENTRY/scripts/build.sh" "$RTL_DIR" "$(tag_of "$n")" || exit 2
done
for pw in $PW_CONFIGS; do
  DEFINES="+define+WRR_N=8 +define+WRR_PRIORITY_W=$pw" bash "$ENTRY/scripts/build.sh" "$RTL_DIR" "${TAG}_n8_pw$pw" || exit 2
done

pass=0; fail=0; failed=()
runone() { if bash "$ENTRY/scripts/run.sh" "$1" "$2" "$3"; then pass=$((pass+1)); else fail=$((fail+1)); failed+=("$3:$1:$2"); fi; }
for n in $CONFIGS; do
  T="$(tag_of "$n")"
  case "$n" in 32|4) RS="$SEEDS";; *) RS="1";; esac
  for t in $(list directed.list); do runone "$t" 1 "$T"; done
  for t in $(list random.list);   do for s in $RS; do runone "$t" "$s" "$T"; done; done
done
for pw in $PW_CONFIGS; do
  T="${TAG}_n8_pw$pw"
  for t in $(list directed.list) $(list random.list); do runone "$t" 1 "$T"; done
done
if command -v iverilog > /dev/null; then
  X4LOG="$ENTRY/build/$TAG/logs"; mkdir -p "$X4LOG"
  if bash "$ENTRY/scripts/run_x4.sh" "$RTL_DIR" > "$X4LOG/ts10_x4state.log" 2>&1; then
    pass=$((pass+1)); echo "PASS  ts10_x4state (Icarus 4-state) [$TAG]"
  else
    fail=$((fail+1)); failed+=("TS-10:x4state"); echo "FAIL  ts10_x4state (Icarus 4-state) [$TAG]  log=$X4LOG/ts10_x4state.log"
  fi
  # TS-10 negative control (always on the fixed RTL with the pointer reset removed): exit 0 = caught
  if bash "$ENTRY/scripts/run_x4.sh" --negative > "$X4LOG/ts10_x4state_negative.log" 2>&1; then
    pass=$((pass+1)); echo "PASS  ts10_x4state_negative (fault caught) [$TAG]"
  else
    fail=$((fail+1)); failed+=("TS-10:x4state-negative"); echo "FAIL  ts10_x4state_negative (fault NOT caught) [$TAG]  log=$X4LOG/ts10_x4state_negative.log"
  fi
else
  # TS-10 is the only 4-state closure of the X/reset rules, so a missing simulator is a NOT-RUN
  # that fails the regression rather than a silent skip.
  fail=$((fail+1)); failed+=("TS-10:NOT-RUN (iverilog not on PATH)"); echo "NOT-RUN  ts10_x4state: iverilog not on PATH (counted as a failure)"
fi
# TS-11 parameter negatives: illegal configurations must be rejected by CHK-PARAM (exit 0 = all rejected)
if [[ "${NEGATIVES:-1}" == 1 ]]; then
  if bash "$ENTRY/scripts/param_neg.sh" "$RTL_DIR"; then pass=$((pass+1)); else fail=$((fail+1)); failed+=("TS-11:param_neg"); fi
fi
echo "=================================================="
echo "REGRESSION [$TAG] RTL=$RTL_DIR configs=N{$CONFIGS} PW{$PW_CONFIGS}@N8 +TS-10(+neg) +TS-11 : $pass passed, $fail failed"
for f in "${failed[@]}"; do echo "  failed: $f"; done
[[ $fail -eq 0 ]]
