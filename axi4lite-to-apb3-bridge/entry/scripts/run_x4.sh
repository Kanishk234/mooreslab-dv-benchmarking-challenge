#!/usr/bin/env bash
# TS-11: 4-state X/Z propagation run (Icarus Verilog), the local evidence for the X/Z rules that
# 2-state Verilator cannot evaluate (A_KNOWN, A_KNOWN_PAYLOAD, M_APB_KNOWN; tests/x4/br_x4_tb.sv).
#
#   scripts/run_x4.sh [RTL_DIR]        (default: dut_bugs/fixed_rtl)
#
# Three runs, each with a required verdict; the script exits non-zero if any differs:
#   clean     the bench as written                                    -> must PASS
#   x_ready   +define+X4_X_READY: DUT AWREADY forced X for 2 cycles   -> must FAIL by X4-CTRL
#   x_prdata  +define+X4_X_PRDATA: X PRDATA in a completing read      -> must FAIL by X4-PAYLOAD
# The two negative controls show that the control-output and payload X checks do fire.
# Environment: IVERILOG (default: iverilog on PATH, -g2012; tested with Icarus 14.0 devel).
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
RTL_DIR="$(cd "${1:-$ENTRY/dut_bugs/fixed_rtl}" && pwd)"
IVERILOG="${IVERILOG:-iverilog}"
OUT="${BUILD_ROOT:-$ENTRY/build}/x4"
mkdir -p "$OUT"
mapfile -t RTL < <(sed -e 's,//.*,,' -e 's/[[:space:]]*$//' -e '/^$/d' -e '/^+/d' "$RTL_DIR/rtl.vf" | sed "s,^,$RTL_DIR/,")
"$IVERILOG" -V 2>&1 | head -1
bad=0
run() {   # name defines expected [required failure id]
  local name=$1 defs=$2 want=$3 why=${4:-} got
  if ! "$IVERILOG" -g2012 $defs -o "$OUT/$name.vvp" "${RTL[@]}" "$ENTRY/tests/x4/br_x4_tb.sv" > "$OUT/$name.build.log" 2>&1; then
    echo "X4 $name: BUILD FAILED"; head -20 "$OUT/$name.build.log"; bad=1; return
  fi
  vvp -n "$OUT/$name.vvp" > "$OUT/$name.log" 2>&1
  if grep -q '^X4-PASS' "$OUT/$name.log"; then got=PASS; else got=FAIL; fi
  # a required FAIL must fail for the stated reason (an X detected), not for a hang
  if [[ $got == FAIL && -n $why ]] && ! grep -q "^X4-FAIL \[$why\]" "$OUT/$name.log"; then got="FAIL (not $why)"; fi
  echo "X4 $name (RTL=${RTL_DIR#$ENTRY/}): $got (required $want${why:+ by $why})"
  grep -E '^X4-(PASS|FAIL)' "$OUT/$name.log" | head -6 | sed 's/^/    /'
  [[ $got == "$want" ]] || bad=1
}
run clean    ""                PASS
run x_ready  "-DX4_X_READY"    FAIL X4-CTRL
run x_prdata "-DX4_X_PRDATA"   FAIL X4-PAYLOAD
[[ $bad -eq 0 ]] && echo "X4: all three verdicts as required" || echo "X4: a verdict differs from the required one"
exit $bad
