#!/usr/bin/env bash
# Seed sweep for the random tests: checks that the TS-08 / TS-09 gates (min_matches floor and
# required SVA covers) hold beyond the regression seeds 1-5, so they are not tuned to them.
#
#   scripts/seed_sweep.sh [FIRST] [LAST]      # default seeds 6..20, fixed RTL, build tag "sweep"
#
# Output: build/sweep.out (one PASS/FAIL line per run, from run.sh); logs in build/sweep/logs.
# scripts/collect_evidence.sh copies the verdicts and each log's valid-byte count into
# results/evidence/seed_sweep.txt. Exit status is non-zero if any run fails.
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
FIRST="${1:-6}"; LAST="${2:-20}"
TESTS="$(sed -e 's/#.*//' -e '/^\s*$/d' "$ENTRY/tests/random.list")"
bash "$ENTRY/scripts/build.sh" "$ENTRY/dut_bugs/fixed_rtl" sweep > "$ENTRY/build/sweep_build.out" 2>&1 || { echo "sweep build failed"; exit 2; }
p=0; f=0; : > "$ENTRY/build/sweep.out"
for t in $TESTS; do
  for s in $(seq "$FIRST" "$LAST"); do
    if bash "$ENTRY/scripts/run.sh" "$t" "$s" sweep >> "$ENTRY/build/sweep.out" 2>&1; then p=$((p+1)); else f=$((f+1)); fi
  done
done
echo "SWEEP seeds $FIRST-$LAST: $p passed, $f failed" | tee -a "$ENTRY/build/sweep.out"
[[ $f -eq 0 ]]
