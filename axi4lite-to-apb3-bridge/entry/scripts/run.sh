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
# covergroup bins of this run go to logs/TEST_sSEED.fcov (merged by scripts/fcov_union.py)
"$OUT/simv" +UVM_TESTNAME="$TEST" +verilator+seed+"$SEED" +verilator+error+limit+1000 \
  +verilator+coverage+file+"$OUT/logs/${TEST}_s${SEED}.fcov" "$@" > "$LOG" 2>&1
RC=$?
NERR=$(grep -c '%Error' "$LOG")
# goal-only functional coverage of this run (illegal/ignore cells removed), appended to the log
if [[ -f "$OUT/logs/${TEST}_s${SEED}.fcov" ]] && command -v python3 > /dev/null; then
  (cd "$ENTRY" && python3 scripts/fcov_union.py --run "$OUT/logs/${TEST}_s${SEED}.fcov" "$TAG") >> "$LOG" 2>&1
fi
if [[ $RC -eq 0 && $NERR -eq 0 ]] && grep -q 'TEST PASSED' "$LOG"; then
  echo "PASS  $TEST seed=$SEED"
  exit 0
fi
FIRST=$(grep -m1 -E '%Error|UVM_ERROR [^:]|UVM_FATAL [^:]' "$LOG" | cut -c1-200)
echo "FAIL  $TEST seed=$SEED rc=$RC sva_errors=$NERR  log=$LOG"
echo "      first: $FIRST"
exit 1
