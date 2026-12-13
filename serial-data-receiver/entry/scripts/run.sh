#!/usr/bin/env bash
# Run one test on a built executable.
#
#   scripts/run.sh TEST [SEED] [TAG] [extra plusargs...]
#
# PASS requires: exit status 0, "TEST PASSED" printed, and no %Error line
# (SVA failures print %Error; UVM_ERROR/UVM_FATAL make the test print TEST FAILED).
# Re-running with the same TEST/SEED/TAG reproduces the run exactly.
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
TEST="${1:?test name}"; SEED="${2:-1}"; TAG="${3:-baseline}"; shift $(( $# < 3 ? $# : 3 ))
OUT="${BUILD_ROOT:-$ENTRY/build}/$TAG"
LOG="$OUT/logs/${TEST}_s${SEED}.log"
mkdir -p "$OUT/logs"
# Each run also writes its covergroup bins to <test>_s<seed>.fcov, merged per configuration
# bin by bin by scripts/fcov_union.py.
"$OUT/simv" +UVM_TESTNAME="$TEST" +verilator+seed+"$SEED" +verilator+error+limit+1000 \
  +verilator+coverage+file+"$OUT/logs/${TEST}_s${SEED}.fcov" "$@" > "$LOG" 2>&1
RC=$?
NERR=$(grep -c '%Error' "$LOG")
if [[ $RC -eq 0 && $NERR -eq 0 ]] && grep -q 'TEST PASSED' "$LOG"; then
  # A run on an alternative golden (+AMB01_START / +AMB04_IDLE / +AMB05_DONTCARE) is an ambiguity study, not
  # sign-off evidence: it is reported as PASS-ALT so a regression summary can never count it.
  if grep -q 'ALTERNATIVE GOLDEN' "$LOG"; then echo "PASS-ALT  $TEST seed=$SEED (alternative golden, not sign-off)"
  else echo "PASS  $TEST seed=$SEED"; fi
  exit 0
fi
FIRST=$(grep -m1 -E '%Error|UVM_ERROR [^:]|UVM_FATAL [^:]' "$LOG" | cut -c1-200)
echo "FAIL  $TEST seed=$SEED rc=$RC sva_errors=$NERR  log=$LOG"
echo "      first: $FIRST"
exit 1
