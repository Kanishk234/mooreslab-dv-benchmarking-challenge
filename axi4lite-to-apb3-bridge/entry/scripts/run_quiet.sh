#!/usr/bin/env bash
# Quiet-PSLVERR build: the APB responder keeps PSLVERR low outside the completing ACCESS cycle
# (+define+BR_APB_QUIET), and apb3_proto_sva is bound with QUIET_PSLVERR = 1, so the
# completer-side rule M_PSLVERR_QUIET (APB §3.4 recommended practice) is checked. The normal
# build drives legal PSLVERR noise instead, to show the bridge samples PSLVERR only in the
# completing cycle (REQ-APB-03).
#
#   scripts/run_quiet.sh [RTL_DIR]     (default: dut_bugs/fixed_rtl)
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
RTL_DIR="${1:-dut_bugs/fixed_rtl}"
cd "$ENTRY"
DEFINES="+define+BR_APB_QUIET" bash scripts/build.sh "$RTL_DIR" quiet || { echo "QUIET: build failed"; exit 1; }
rc=0
for t in br_smoke_test br_apb_rw_test br_strobe_test br_error_test; do
  if bash scripts/run.sh "$t" 1 quiet > /dev/null 2>&1; then r=PASS; else r=FAIL; rc=1; fi
  echo "$r  $t seed=1 [quiet]"
done
echo "QUIET [quiet] RTL=$RTL_DIR : $([[ $rc -eq 0 ]] && echo all passed || echo FAILURES)"
exit $rc
