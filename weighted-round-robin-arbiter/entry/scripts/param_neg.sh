#!/usr/bin/env bash
# TS-11 (negative): illegal DUT parameterisations must be rejected by CHK-PARAM (tb_top.sv)
# before any stimulus runs. Each case builds the bench and runs the smoke test; the case
# passes when the run stops with a CHK-PARAM fatal.
#   N=12                     not a power of two (MAS §3, §15)
#   PRIORITY_W=8, CREDIT_W=8 the largest refill 2^8 = 256 does not fit in CREDIT_W (MAS §6.2)
#
#   scripts/param_neg.sh [RTL_DIR]
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
RTL_DIR="${1:-$ENTRY/dut_bugs/fixed_rtl}"
pass=0; fail=0
check() {   # $1 tag, $2 defines
  if ! DEFINES="$2" bash "$ENTRY/scripts/build.sh" "$RTL_DIR" "$1" > /dev/null 2>&1; then
    echo "PARAM-NEG $1: build failed (counts as rejected only if CHK-PARAM is reported)"; fail=$((fail+1)); return
  fi
  bash "$ENTRY/scripts/run.sh" wrr_smoke_test 1 "$1" > /dev/null 2>&1
  if grep -aq "CHK-PARAM" "${BUILD_ROOT:-$ENTRY/build}/$1/logs/wrr_smoke_test_s1.log"; then
    echo "PARAM-NEG $1: rejected by CHK-PARAM (expected)"; pass=$((pass+1))
  else
    echo "PARAM-NEG $1: NOT rejected"; fail=$((fail+1))
  fi
}
check neg_n12  "+define+WRR_N=12"
check neg_pw8  "+define+WRR_N=8 +define+WRR_PRIORITY_W=8 +define+WRR_CREDIT_W=8"
echo "PARAM-NEG: $pass rejected as expected, $fail not"
[[ $fail -eq 0 ]]
