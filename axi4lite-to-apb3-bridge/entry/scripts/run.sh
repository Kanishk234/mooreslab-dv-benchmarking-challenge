#!/usr/bin/env bash
# Run one test on a built executable.
#
#   scripts/run.sh TEST [SEED] [TAG] [extra plusargs...]
#
# PASS requires: exit status 0, "TEST PASSED" printed, no %Error line, no ILLEGAL BIN HIT and
# a goal-only percentage for every covergroup (SVA failures print %Error; UVM_ERROR/UVM_FATAL
# make the test print TEST FAILED; a hit illegal_bins cell is reported by scripts/fcov_union.py;
# the log ends with one "FCOV <covergroup> samples=<n> pct=<p>" line per covergroup).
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
# A hit on an illegal_bins cell is a DUT error even where Verilator records it only as a bin
# (cross-level illegal_bins): fcov_union.py prints ILLEGAL BIN HIT for it, and the run fails.
NILL=$(grep -c 'ILLEGAL BIN HIT' "$LOG")
# One combined line per covergroup: the in-simulation sample count (br_coverage report_phase)
# with this run's goal-only percentage (FCOV-GOAL from fcov_union.py). A covergroup that
# reported samples but has no percentage (coverage file missing or unreadable) fails the run.
NMISS=0
SAMPLES=$(grep -o 'FCOV br_[a-z0-9_]* samples=[0-9]*' "$LOG" | awk '{sub("samples=", "", $3); print $2, $3}' | sort -u)
while read -r cg n; do
  [[ -z "${cg:-}" ]] && continue
  p=$(awk -v cg="$cg" '$1 == "FCOV-GOAL" && $3 == cg { sub("pct=", "", $5); print $5; exit }' "$LOG")
  if [[ -z "$p" ]]; then
    echo "FCOV-MISSING $cg samples=$n: no goal percentage for this run" >> "$LOG"; NMISS=$((NMISS + 1))
  else
    echo "FCOV $cg samples=$n pct=$p" >> "$LOG"
  fi
done <<< "$SAMPLES"
[[ -z "$SAMPLES" ]] && { echo "FCOV-MISSING: no FCOV sample lines in the log" >> "$LOG"; NMISS=1; }
if [[ $RC -eq 0 && $NERR -eq 0 && $NILL -eq 0 && $NMISS -eq 0 ]] && grep -q 'TEST PASSED' "$LOG"; then
  echo "PASS  $TEST seed=$SEED"
  exit 0
fi
FIRST=$(grep -m1 -E '%Error|UVM_ERROR [^:]|UVM_FATAL [^:]|ILLEGAL BIN HIT|FCOV-MISSING' "$LOG" | cut -c1-200)
echo "FAIL  $TEST seed=$SEED rc=$RC sva_errors=$NERR illegal_bins=$NILL fcov_missing=$NMISS  log=$LOG"
echo "      first: $FIRST"
exit 1
