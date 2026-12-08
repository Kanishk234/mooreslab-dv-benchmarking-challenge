#!/usr/bin/env bash
# Run one test on a built executable.
#
#   scripts/run.sh TEST [SEED] [TAG] [extra plusargs...]
#
# PASS requires: exit status 0, "TEST PASSED" printed, no %Error line and no ILLEGAL BIN HIT
# (SVA failures print %Error; UVM_ERROR/UVM_FATAL make the test print TEST FAILED).
# Negative test TS-19: the RTL's expected ID-mismatch errors must match the injected faults
# one for one (see NEG-CHECK below); only those lines are exempt.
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
# Goal-only functional coverage of this run, appended to the log. A sampled illegal_bins
# value (coverpoint or cross, incl. the cov/fcov_exclusions.txt mirrors) is a DUT or protocol
# error: fcov_union.py prints "ILLEGAL BIN HIT" for it and the run fails.
if [[ -f "$OUT/logs/${TEST}_s${SEED}.fcov" ]] && command -v python3 > /dev/null; then
  (cd "$ENTRY" && python3 scripts/fcov_union.py --run "$OUT/logs/${TEST}_s${SEED}.fcov" "$TAG") >> "$LOG" 2>&1
fi
NILL=$(grep -c 'ILLEGAL BIN HIT' "$LOG")
# Negative test TS-19 (dma_idfault_test): the AXI slave injected wrong RID / BID values and
# the scoreboard printed "ID-FAULT injected r=<n> b=<m>". The RTL's design-time assertions
# (MAS addendum §24.3) must flag each of them exactly once ("AXI RID mismatch" / "AXI BID
# mismatch" %Error lines); those expected lines are not counted as failures, any other
# %Error is. Too few (a fault not flagged) or too many messages fail the run.
INJ=$(grep -m1 -o 'ID-FAULT injected r=[0-9]* b=[0-9]*' "$LOG")
if [[ -n $INJ ]]; then
  IR=$(echo "$INJ" | sed 's/.*r=\([0-9]*\) b=.*/\1/'); IB=$(echo "$INJ" | sed 's/.*b=\([0-9]*\)$/\1/')
  GR=$(grep -c '%Error.*AXI RID mismatch' "$LOG"); GB=$(grep -c '%Error.*AXI BID mismatch' "$LOG")
  echo "NEG-CHECK: injected RID faults=$IR BID faults=$IB; RTL flagged RID=$GR BID=$GB" >> "$LOG"
  if [[ $GR -ne $IR || $GB -ne $IB || $((IR + IB)) -eq 0 ]]; then
    echo "FAIL  $TEST seed=$SEED: RTL ID assertion count does not match the injected faults ($INJ, flagged RID=$GR BID=$GB)  log=$LOG"
    exit 1
  fi
  NERR=$((NERR - GR - GB))
fi
if [[ $RC -eq 0 && $NERR -eq 0 && $NILL -eq 0 ]] && grep -q 'TEST PASSED' "$LOG"; then
  echo "PASS  $TEST seed=$SEED"
  exit 0
fi
FIRST=$(grep -m1 -E '%Error|UVM_ERROR [^:]|UVM_FATAL [^:]|ILLEGAL BIN HIT' "$LOG" | cut -c1-200)
echo "FAIL  $TEST seed=$SEED rc=$RC sva_errors=$NERR illegal_bins=$NILL  log=$LOG"
echo "      first: $FIRST"
exit 1
