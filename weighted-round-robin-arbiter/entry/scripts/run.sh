#!/usr/bin/env bash
# Run one test on a built executable.
#
#   scripts/run.sh TEST [SEED] [TAG] [extra plusargs...]
#   RUN_NAME=<name> names the log and coverage file (default TEST_sSEED); regress.sh uses it
#   for the single-scenario runs so they do not overwrite the full run's files.
#
# PASS requires: exit status 0, "TEST PASSED" printed, and no %Error line (SVA failures
# print %Error; UVM errors make the test print TEST FAILED and $fatal).
# The shipped RTL prints a "RTL: ..." $display on every combinational evaluation; those
# lines are dropped from the log (set KEEP_RTL_DISPLAY=1 to keep them).
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
TEST="${1:?test name}"; SEED="${2:-1}"; TAG="${3:-baseline}"; shift $(( $# < 3 ? $# : 3 ))
OUT="${BUILD_ROOT:-$ENTRY/build}/$TAG"
NAME="${RUN_NAME:-${TEST}_s${SEED}}"
LOG="$OUT/logs/${NAME}.log"
SFX=""; [[ -n "${RUN_NAME:-}" ]] && SFX=" ($RUN_NAME)"
mkdir -p "$OUT/logs"
if [[ "${KEEP_RTL_DISPLAY:-0}" == 1 ]]; then FILTER=(cat); else FILTER=(grep -av ' RTL: '); fi
# covergroup bins of this run go to logs/NAME.fcov (merged by scripts/fcov_union.py)
"$OUT/simv" +UVM_TESTNAME="$TEST" +verilator+seed+"$SEED" +verilator+error+limit+1000 \
  +verilator+coverage+file+"$OUT/logs/${NAME}.fcov" "$@" 2>&1 \
  | "${FILTER[@]}" > "$LOG"
RC=${PIPESTATUS[0]}
NERR=$(grep -c '%Error' "$LOG")
if [[ $RC -eq 0 && $NERR -eq 0 ]] && grep -q 'TEST PASSED' "$LOG"; then
  echo "PASS  $TEST seed=$SEED [$TAG]$SFX"
  exit 0
fi
FIRST=$(grep -m1 -E '%Error|UVM_ERROR [^:]|UVM_FATAL [^:]' "$LOG" | cut -c1-220)
echo "FAIL  $TEST seed=$SEED [$TAG]$SFX rc=$RC sva_errors=$NERR  log=$LOG"
echo "      first: $FIRST"
exit 1
