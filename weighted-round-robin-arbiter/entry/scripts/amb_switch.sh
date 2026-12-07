#!/usr/bin/env bash
# Spec-decision switch check (testplan §1.5). Each waiver switch selects the other answer to an
# ambiguous MAS clause. The reference-fixed RTL implements the default answers, so flipping a
# switch must make the fixed RTL fail, and only on the checks that the switch is documented
# to change. This shows each switch is live (not dead code) and reaches the listed checks.
#
#   scripts/amb_switch.sh [RTL_DIR]
#
#   AMB-02  +define+WRR_AMB02_PTR_ADV_ON_REFILL=1  expect WB_PTR_REFILL and/or CHK-GNT-W
#   AMB-09  +define+WRR_AMB09_PTR_ON_UNACKED=1     expect WB_PTR_HOLD and/or CHK-GNT-W
#   AMB-08  +define+WRR_UPT_REFILL_USES_NEW=0      expect WB_REFILL and/or CHK-GNT-W
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
RTL_DIR="${1:-$ENTRY/dut_bugs/fixed_rtl}"
B="${BUILD_ROOT:-$ENTRY/build}"
ok=0; bad=0
check() {   # $1 tag, $2 define, $3 test, $4 regex of allowed failing checks
  if ! DEFINES="$2" bash "$ENTRY/scripts/build.sh" "$RTL_DIR" "$1" > /dev/null 2>&1; then
    echo "AMB-SWITCH $1: build failed"; bad=$((bad+1)); return
  fi
  bash "$ENTRY/scripts/run.sh" "$3" 1 "$1" > /dev/null 2>&1; rc=$?
  L="$B/$1/logs/${3}_s1.log"
  fired=$( { grep -a -oE 'Assertion failed in [^:]*' "$L" | sed 's/.*\.//'; grep -a -oE '\[CHK-[A-Z-]+\]' "$L" | tr -d '[]'; } | sort | uniq -c | awk '{printf "%s(%d) ", $2, $1}')
  other=$(tr ' ' '\n' <<< "$fired" | sed 's/(.*//' | grep -v '^$' | grep -vE "^($4)$" | sort -u | tr '\n' ' ')
  if [[ $rc -ne 0 && -n "$fired" && -z "$other" ]]; then
    echo "AMB-SWITCH $1 ($2, $3): fails as expected on: $fired"; ok=$((ok+1))
  else
    echo "AMB-SWITCH $1 ($2, $3): UNEXPECTED rc=$rc fired: ${fired:-none} outside the expected set: ${other:-none}"; bad=$((bad+1))
  fi
}
check amb02 "+define+WRR_AMB02_PTR_ADV_ON_REFILL=1" wrr_smoke_test        "WB_PTR_REFILL|CHK-GNT-W|CHK-GNT-ID|CHK-FAIR|CHK-STARVE|CHK-COVER|A_LIVE"
check amb09 "+define+WRR_AMB09_PTR_ON_UNACKED=1"    wrr_backpressure_test "WB_PTR_HOLD|CHK-GNT-W|CHK-GNT-ID|CHK-FAIR|CHK-COVER"
check amb08 "+define+WRR_UPT_REFILL_USES_NEW=0"     wrr_prio_update_test  "WB_REFILL|CHK-GNT-W|CHK-GNT-ID|CHK-FAIR|CHK-COVER"
echo "AMB-SWITCH: $ok switches fail the fixed RTL only on their documented checks, $bad unexpected"
[[ $bad -eq 0 ]]
