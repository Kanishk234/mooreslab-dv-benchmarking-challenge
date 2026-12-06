#!/usr/bin/env bash
# TS-10: 4-state X/reset sign-off on Icarus Verilog (REQ-OUT-03).
#
#   scripts/run_x4.sh [RTL_DIR]      run tests/x4state/serial_x4_tb.sv against RTL_DIR
#                                    (default dut_bugs/fixed_rtl)
#   scripts/run_x4.sh --negative     negative control: mutant M9 (reset does not clear done)
#                                    applied to a copy of fixed_rtl; TS-10 must FAIL
#
# Exit status: 0 when the outcome is the expected one (pass, or fail for --negative).
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${BUILD_ROOT:-$ENTRY/build}/x4"
mkdir -p "$OUT"
NEG=0
if [[ "${1:-}" == "--negative" ]]; then NEG=1; shift; fi
RTL="${1:-$ENTRY/dut_bugs/fixed_rtl}"

if [[ $NEG -eq 1 ]]; then
  M="$OUT/m9_rtl"; rm -rf "${M:?}"; mkdir -p "$M"; cp "$RTL"/*.sv "$M"/
  # same edit as M9 in scripts/mutate.sh
  sed -i "s/^            done        <= 1'b0;/            ;/" "$M/serial_dp.sv"
  grep -q "^            done        <= 1'b0;" "$M/serial_dp.sv" && { echo "M9 edit not applied"; exit 2; }
  RTL="$M"
fi

iverilog -g2012 -o "$OUT/sim" "$ENTRY/tests/x4state/serial_x4_tb.sv" "$RTL/parity.sv" "$RTL/serial_dp.sv" \
  > "$OUT/build.log" 2>&1 || { cat "$OUT/build.log"; exit 2; }
vvp -n "$OUT/sim" > "$OUT/run.log" 2>&1
grep -E "X4_|TS10" "$OUT/run.log" | head -20

if grep -q "TS10 PASSED" "$OUT/run.log"; then res=pass; else res=fail; fi
if [[ $NEG -eq 1 ]]; then
  [[ $res == fail ]] && { echo "NEGATIVE CONTROL: M9 caught by TS-10 (expected)"; exit 0; }
  echo "NEGATIVE CONTROL: M9 NOT caught"; exit 1
fi
[[ $res == pass ]]
