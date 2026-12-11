#!/usr/bin/env bash
# TS-10: 4-state X/reset sign-off on Icarus Verilog (REQ-GNT-04, REQ-RST-01).
#
#   scripts/run_x4.sh [RTL_DIR]      run tests/x4state/wrr_x4_tb.sv against RTL_DIR
#                                    (default dut_bugs/fixed_rtl) at N = 4, 8, 32 (X4_NS)
#   scripts/run_x4.sh --negative     negative control: the pointer reset is removed from a
#                                    copy of fixed_rtl; TS-10 must FAIL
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
  M="$OUT/neg_rtl"; rm -rf "${M:?}"; mkdir -p "$M"; cp "$RTL"/*.sv "$M"/
  sed -i "s/^            pointer_r <= '0;/            ;  \/\/ negative control: pointer not reset/" "$M/weighted_round_robin.sv"
  grep -q "negative control: pointer not reset" "$M/weighted_round_robin.sv" || { echo "negative-control edit not applied"; exit 2; }
  RTL="$M"
fi

# Icarus Verilog 12 lacks two constructs the RTL uses, so a temporary copy gets two
# semantics-preserving rewrites (the source files themselves are never modified):
#  1. `break;` (exactly one, in the scan loop `for (k = 0; k < N; k++) ... found = 1; break;`)
#     becomes `k = N;`, which leaves the same loop at the same point with the same idx/found;
#  2. the whole-array copy `prio_current = prio_reg;` becomes an element-by-element loop.
C="$OUT/icarus_rtl"; rm -rf "${C:?}"; mkdir -p "$C"; cp "$RTL"/*.sv "$C"/
[[ $(grep -c "break;" "$C/weighted_round_robin.sv") -eq 1 ]] || { echo "expected exactly one break in the RTL"; exit 2; }
[[ $(grep -c "prio_current = prio_reg;" "$C/weighted_round_robin.sv") -eq 1 ]] || { echo "expected one prio_current copy"; exit 2; }
sed -i -e 's/break;/k = N;  \/\/ Icarus: replaces break (same loop exit)/' \
       -e 's/prio_current = prio_reg;/for (int q = 0; q < N; q++) prio_current[q] = prio_reg[q];  \/\/ Icarus: element copy/' \
       "$C/weighted_round_robin.sv"
RTL="$C"

# The bench is parametric in N (+define X4_N); the X / reset rules are checked at N = 4, 8 and
# 32 (X4_NS), so the 4-state evidence is not tied to one configuration. The negative control
# runs at the first N only (one failing configuration is enough to show the check is live).
X4_NS="${X4_NS:-4 8 32}"
[[ $NEG -eq 1 ]] && X4_NS="${X4_NS%% *}"
res=pass
for n in $X4_NS; do
  iverilog -g2012 -DX4_N=$n -o "$OUT/sim_n$n" "$ENTRY/tests/x4state/wrr_x4_tb.sv" "$RTL/weighted_round_robin.sv" \
    > "$OUT/build_n$n.log" 2>&1 || { cat "$OUT/build_n$n.log"; exit 2; }
  vvp -n "$OUT/sim_n$n" > "$OUT/run_n$n.log" 2>&1
  grep -E "X4_|TS10" "$OUT/run_n$n.log" | head -20
  grep -q "TS10 PASSED" "$OUT/run_n$n.log" || res=fail
done
if [[ $NEG -eq 1 ]]; then
  [[ $res == fail ]] && { echo "NEGATIVE CONTROL: unreset pointer caught by TS-10 (expected)"; exit 0; }
  echo "NEGATIVE CONTROL: unreset pointer NOT caught"; exit 1
fi
[[ $res == pass ]]
