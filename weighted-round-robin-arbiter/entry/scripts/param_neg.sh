#!/usr/bin/env bash
# TS-11 (negative): illegal DUT parameterisations must be rejected by CHK-PARAM (tb_top.sv)
# before any stimulus runs. Each case builds the bench and runs the smoke test; the case
# passes only when all three hold: the run exits non-zero, the log reports CHK-PARAM, and
# the log contains no TEST PASSED (no stimulus phase completed).
#   N=12                     not a power of two (MAS §3, §15)
#   PRIORITY_W=8, CREDIT_W=8 the largest refill 2^8 = 256 does not fit in CREDIT_W (MAS §6.2)
#   N=8, ID_BITS=4           ID_BITS != $clog2(N): prio_id / gnt_id could name a requestor >= N (MAS §15, §16.1)
#   N=8, PRIORITY_W=1        below the DV-supported minimum PRIORITY_W = 2 (testplan W-07)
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
  bash "$ENTRY/scripts/run.sh" wrr_smoke_test 1 "$1" > /dev/null 2>&1; rc=$?
  L="${BUILD_ROOT:-$ENTRY/build}/$1/logs/wrr_smoke_test_s1.log"
  if [[ $rc -ne 0 ]] && grep -aq "CHK-PARAM" "$L" && ! grep -aq "TEST PASSED" "$L"; then
    echo "PARAM-NEG $1: rejected by CHK-PARAM before any stimulus (rc=$rc, expected)"; pass=$((pass+1))
  else
    echo "PARAM-NEG $1: NOT rejected (rc=$rc)"; fail=$((fail+1))
  fi
}
check neg_n12  "+define+WRR_N=12"
check neg_pw8  "+define+WRR_N=8 +define+WRR_PRIORITY_W=8 +define+WRR_CREDIT_W=8"
check neg_id4  "+define+WRR_N=8 +define+WRR_ID_BITS=4"
check neg_pw1  "+define+WRR_N=8 +define+WRR_PRIORITY_W=1"
echo "PARAM-NEG: $pass rejected as expected, $fail not"
[[ $fail -eq 0 ]]
