#!/usr/bin/env bash
# Build and run the full regression.
#
#   scripts/regress.sh [RTL_DIR] [TAG]
#
# Directed tests in tests/directed.list run with DIRECTED_SEEDS (default "1 2 3"): their scenario
# is fixed, but payload fields (data values, idle gaps, reset widths) come from $urandom, so three
# seeds vary the incidental values while keeping every directed check. Fully directed tests in
# tests/fixed.list use no $urandom, so every seed gives the identical run: they run once, with
# FIXED_SEEDS (default "1"), and count as one distinct run each. The random tests run
# with SEEDS (default "1 2 3 4 5"). Then TS-10 (4-state X sign-off on Icarus) runs when
# iverilog is on PATH; without iverilog TS-10 is reported NOT-RUN and counted as a failure.
# Exit status is non-zero if any test fails.
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
RTL_DIR="${1:-${RTL_DIR:-$ENTRY/../sample/rtl}}"
TAG="${2:-${TAG:-baseline}}"
SEEDS="${SEEDS:-1 2 3 4 5}"
DIRECTED_SEEDS="${DIRECTED_SEEDS:-1 2 3}"
FIXED_SEEDS="${FIXED_SEEDS:-1}"

bash "$ENTRY/scripts/build.sh" "$RTL_DIR" "$TAG" || exit 2

DIRECTED=$(sed -e 's/#.*//' -e '/^\s*$/d' "$ENTRY/tests/directed.list")
FIXED_T=$(sed -e 's/#.*//' -e '/^\s*$/d' "$ENTRY/tests/fixed.list")
RANDOM_T=$(sed -e 's/#.*//' -e '/^\s*$/d' "$ENTRY/tests/random.list")

pass=0; fail=0; failed=()
# Sign-off guard: the alternative-golden and study switches (+AMB01_START/+AMB01_ACK, +AMB04_IDLE/+AMB04_ACK,
# +AMB05_DONTCARE/+AMB05_ACK, +SB_ONLY) are for scripts/amb_check.sh and scripts/mutate.sh only.
# The list runs pass no plusargs to run.sh (the one fixed exception is TS-07d's +RST_EXTERNAL
# +RST_EXT_PULSES=5, a reset-ownership mode, not a study switch), every list entry must be a plain test name, and
# after the runs every log is searched for the "not a sign-off run" banners those switches
# print, so a sign-off regression cannot pass with any of them active.
for t in $FIXED_T $DIRECTED $RANDOM_T; do
  if [[ ! $t =~ ^serial_[a-z0-9_]+_test$ ]]; then
    echo "SIGNOFF-GUARD: '$t' in tests/*.list is not a plain test name (plusargs are not allowed in sign-off lists)"; exit 2
  fi
done
for t in $FIXED_T; do
  for s in $FIXED_SEEDS; do
    if bash "$ENTRY/scripts/run.sh" "$t" "$s" "$TAG"; then pass=$((pass+1)); else fail=$((fail+1)); failed+=("$t:$s"); fi
  done
done
for t in $DIRECTED; do
  for s in $DIRECTED_SEEDS; do
    if bash "$ENTRY/scripts/run.sh" "$t" "$s" "$TAG"; then pass=$((pass+1)); else fail=$((fail+1)); failed+=("$t:$s"); fi
  done
done
for t in $RANDOM_T; do
  for s in $SEEDS; do
    if bash "$ENTRY/scripts/run.sh" "$t" "$s" "$TAG"; then pass=$((pass+1)); else fail=$((fail+1)); failed+=("$t:$s"); fi
  done
done
# TS-07d: the external reset owner (tb/serial_rst_driver.sv +RST_EXT_PULSES, line driver
# +RST_EXTERNAL). Not a study switch: the run is checked like any other, and must also show
# all pulses driven and at least one item abandoned by the driver's external-reset abort path.
EXT_LOG="$ENTRY/build/$TAG/logs/serial_all_data_test_s101.log"
if bash "$ENTRY/scripts/run.sh" serial_all_data_test 101 "$TAG" +RST_EXTERNAL +RST_EXT_PULSES=5 \
   && grep -a -q "mid-run pulses driven=5" "$EXT_LOG" && grep -a -q -E "external-reset aborts=[1-9]" "$EXT_LOG"; then
  pass=$((pass+1)); echo "PASS  TS-07d external reset owner (serial_all_data_test seed 101) [$TAG]"
else
  fail=$((fail+1)); failed+=("TS-07d:serial_all_data_test:101 (+RST_EXTERNAL +RST_EXT_PULSES=5)"); echo "FAIL  TS-07d external reset owner [$TAG]"
fi
if command -v iverilog > /dev/null; then
  mkdir -p "$ENTRY/build/$TAG/logs"
  if bash "$ENTRY/scripts/run_x4.sh" "$RTL_DIR" > "$ENTRY/build/$TAG/logs/ts10_x4state.log" 2>&1; then
    pass=$((pass+1)); echo "PASS  ts10_x4state (Icarus 4-state) [$TAG]"
  else
    fail=$((fail+1)); failed+=("TS-10:x4state"); echo "FAIL  ts10_x4state (Icarus 4-state) [$TAG]"
  fi
else
  # TS-10 is the only closure of REQ-OUT-03 (4-state outputs), so a missing simulator is a
  # NOT-RUN that fails the regression rather than a silent skip.
  fail=$((fail+1)); failed+=("TS-10:NOT-RUN (iverilog not on PATH)"); echo "NOT-RUN  ts10_x4state: iverilog not on PATH (counted as a failure)"
fi
study=$(grep -l -i -E "not a sign-off run|AMB0[145]-ALT|TPUT10-ALT|SB_ONLY-SUPPRESSED" "$ENTRY/build/$TAG/logs/"*.log 2>/dev/null)
if [[ -n $study ]]; then
  fail=$((fail+1)); failed+=("SIGNOFF-GUARD: study switch active in $(echo $study | wc -w) log(s)")
  echo "SIGNOFF-GUARD: these runs had an alternative-golden or study switch active:"; echo "$study"
else
  echo "SIGNOFF-GUARD: no *_ACK / alternative-golden / SB_ONLY switch active in any log"
fi
# VERDICT-SPLIT TOTAL: failures of checks that rest on a provisional reading (AMB-01/04/05,
# testplan §1.3) summed apart from the unambiguous ones, over every UVM log of this regression.
grep -a -h -o 'VERDICT-SPLIT spec_unambiguous=[0-9]* provisional AMB-01=[0-9]* AMB-04=[0-9]* AMB-05=[0-9]*' \
     "$ENTRY/build/$TAG/logs/"*.log 2>/dev/null \
  | awk -F'[= ]' '{s+=$3; a+=$6; b+=$8; c+=$10; n++}
         END {printf "VERDICT-SPLIT TOTAL [%d runs]: spec_unambiguous=%d provisional AMB-01=%d AMB-04=%d AMB-05=%d%s\n", n, s, a, b, c, (n == 0) ? " (no run reached report_phase: each stopped at an illegal coverage bin or $fatal; see the first-failure lines)" : ""}'
echo "=================================================="
echo "REGRESSION [$TAG] RTL=$RTL_DIR : $pass passed, $fail failed"
for f in "${failed[@]}"; do echo "  failed: $f"; done
[[ $fail -eq 0 ]]
