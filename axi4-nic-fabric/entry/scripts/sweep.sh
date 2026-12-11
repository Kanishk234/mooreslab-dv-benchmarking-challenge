#!/usr/bin/env bash
# Seed sweep of the constrained-random test (TS-09) beyond the regression's seeds 1-5.
#
#   scripts/sweep.sh [RTL_DIR] [TAG]        (default: dut_bugs/fixed_rtl, tag sweep)
#   SWEEP_SEEDS="6 7 8" scripts/sweep.sh     (default: seeds 6..25, i.e. 20 more seeds)
#   SWEEP_TESTS="nic_random_test nic_id_test" (default: nic_random_test)
#
# Each run uses a fresh seed, so the random port subsets, shapes, IDs, knobs (including the
# responder ID noise, m_id_upper_noise) and reset points differ from the regression seeds.
# Prints one line per run and a SWEEP summary; exit status is non-zero if any run fails.
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
RTL_DIR="${1:-$ENTRY/dut_bugs/fixed_rtl}"
TAG="${2:-sweep}"
SEEDS="${SWEEP_SEEDS:-$(seq -s ' ' 6 25)}"
TESTS="${SWEEP_TESTS:-nic_random_test}"

bash "$ENTRY/scripts/build.sh" "$RTL_DIR" "$TAG" > /dev/null || { echo "SWEEP [$TAG]: build failed"; exit 2; }
pass=0; fail=0; failed=()
for t in $TESTS; do
  for s in $SEEDS; do
    if bash "$ENTRY/scripts/run.sh" "$t" "$s" "$TAG" > /dev/null 2>&1; then pass=$((pass+1)); r=PASS
    else fail=$((fail+1)); failed+=("$t:$s"); r=FAIL; fi
    log="${BUILD_ROOT:-$ENTRY/build}/$TAG/logs/${t}_s${s}.log"
    echo "SWEEP $t seed $s: $r $(grep -a -m1 -oE 'txns_checked=[0-9]+|checked [0-9]+ transactions' "$log" 2>/dev/null)"
  done
done
echo "SWEEP [$TAG] RTL=$RTL_DIR : $pass passed, $fail failed ($(echo $SEEDS | wc -w) seeds x $(echo $TESTS | wc -w) tests)"
for f in "${failed[@]}"; do echo "  failed: $f"; done
[[ $fail -eq 0 ]]
